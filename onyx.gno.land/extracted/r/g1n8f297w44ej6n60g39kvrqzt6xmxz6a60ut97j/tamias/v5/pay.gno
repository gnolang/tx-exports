package tamias

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/g1n8f297w44ej6n60g39kvrqzt6xmxz6a60ut97j/tamias/policy/v2"
)

// Pay asks the job to pay amount ugnot to payee. op is the caller's own id
// for this payment: the same caller and op always return the first result
// and never pay twice. Refusals are returned and stored, not panicked, so
// the record survives. It returns the state and, if refused, the reason.
func Pay(cur realm, id uint64, op string, payee address, amount int64, memo string) (string, string) {
	caller, self := enter(cur)
	j := mustJob(id)
	mustName(op, "op")
	mustText(memo, maxMemo, "memo")
	// A replay returns the first result, from the full record or from its
	// compacted receipt, and never pays again.
	if state, reason, _, _, ok := j.receipt(caller, op); ok {
		return state, reason
	}

	now := time.Now().Unix()
	// The window is pruned in memory; it is stored again only when a
	// payment passes, so a refusal writes nothing to it.
	var recent []policy.Spend
	if j.Params.WindowSecs > 0 {
		recent = policy.Prune(j.recent(), j.Params.WindowSecs, now)
	}
	ag := j.agent(caller)
	py := j.payee(payee)
	var cat *Category
	if py != nil {
		cat = j.category(py.Category)
	}

	req := policy.Request{
		Now:          now,
		Amount:       amount,
		JobActive:    j.Status == Active,
		ExpiresAt:    j.ExpiresAt,
		AgentKnown:   ag != nil,
		PayeeAllowed: py != nil && !py.Removed && payee != self,
		PerTxCap:     j.Params.PerTxCap,
		Budget:       policy.Limit{Max: j.Params.Budget, Used: j.Spent + j.Reserved},
		Deposited:    j.Deposited,
		Window:       policy.WindowFor(j.Params, recent),
	}
	if ag != nil {
		req.AgentRevoked = j.revoked(ag)
		req.Agent = ag.Lim
	}
	if cat != nil && cat.Lim.Max > 0 {
		req.HasCategory = true
		req.Category = cat.Lim
	}

	p := &Payment{
		Op: op, Agent: caller, Payee: payee, Amount: amount, Memo: memo,
		At: now, Height: runtime.ChainHeight(), PolicyVersion: j.PolicyVersion,
	}
	if cat != nil {
		p.Category = cat.Name
	}

	d := policy.Evaluate(req)
	if ag == nil || req.AgentRevoked {
		// Strangers and revoked agents are refused without a stored record,
		// so they cannot grow a job's state, bury its real decisions or fill
		// its history up to maxDecisions. The event is kept.
		chain.Emit("Refused", "job", idStr(id), "agent", caller.String(), "reason", d.Reason)
		return Denied, d.Reason
	}
	hold := d.OK() && policy.NeedsApproval(j.Params.ApprovalMode, j.Params.Threshold, amount)
	if hold && j.Pending.Size() >= maxPending {
		d = policy.Decision{Reason: TooManyPending, Max: maxPending, Left: 0}
	}
	// A job with a full history stores nothing more: a refusal keeps its
	// reason as an event only, and a payment that would pass is refused with
	// HISTORY_FULL. Approvals, Close and the refund still work.
	full := j.Seq >= uint64(maxDecisions)
	if !d.OK() {
		root := j.root(ag)
		if full || root.Refused >= maxRefusals {
			chain.Emit("Refused", "job", idStr(id), "agent", caller.String(), "reason", d.Reason)
			return Denied, d.Reason
		}
		root.Refused++
		p.State, p.Reason, p.Max, p.Left = Denied, d.Reason, d.Max, d.Left
		j.record(p)
		j.Refusals++
		chain.Emit("Refused", "job", idStr(id), "seq", strconv.FormatUint(p.Seq, 10),
			"agent", caller.String(), "reason", d.Reason)
		return Denied, d.Reason
	}
	if full {
		chain.Emit("Refused", "job", idStr(id), "agent", caller.String(), "reason", HistoryFull)
		return Denied, HistoryFull
	}

	// Every check passed: count the amount against every limit.
	ag.Lim.Used += amount
	if cat != nil {
		cat.Lim.Used += amount
	}
	if j.Params.WindowSecs > 0 {
		j.setRecent(append(recent, policy.Spend{At: now, Amount: amount}))
	}

	if hold {
		j.Reserved += amount
		p.State = Pending
		p.ExpiresAt = now + j.ApprovalSecs
		j.record(p)
		j.Pending.Set(pad(p.Seq), true)
		chain.Emit("Held", "job", idStr(id), "seq", strconv.FormatUint(p.Seq, 10), "agent", caller.String())
		return Pending, ""
	}

	j.Spent += amount
	ag.Spent += amount
	p.State = Paid
	j.record(p)
	chain.Emit("Paid", "job", idStr(id), "seq", strconv.FormatUint(p.Seq, 10),
		"agent", caller.String(), "payee", payee.String(), "amount", strconv.FormatInt(amount, 10))
	send(cur, payee, amount)
	return Paid, ""
}

func mustPending(j *Job, agent address, op string) *Payment {
	p := j.payment(agent, op)
	if p == nil || p.State != Pending {
		panic("tamias: no pending payment for that agent and op")
	}
	return p
}

// Approve pays a held payment. The rules that could have changed since it
// was held are checked again; if one fails, the payment is rejected with
// that reason and its reservation is released. If only the rate window is
// full, it returns PENDING_APPROVAL with RATE_LIMITED and stays held.
func Approve(cur realm, id uint64, agent address, op string) (string, string) {
	caller, self := enter(cur)
	j := mustJob(id)
	if !j.isApprover(caller) {
		panic("tamias: not an approver for this job")
	}
	p := mustPending(j, agent, op)
	if j.Status == Paused {
		panic("tamias: job is paused; resume it first")
	}
	now := time.Now().Unix()
	if now >= p.ExpiresAt {
		release(j, p, Expired, ApprovalExpired, caller, now)
		return Expired, ApprovalExpired
	}

	ag := j.agent(p.Agent)
	py := j.payee(p.Payee)
	reason := ""
	switch {
	case j.ExpiresAt != 0 && now >= j.ExpiresAt:
		reason = policy.JobExpired
	case j.revoked(ag):
		reason = policy.AgentRevoked
	case py == nil || py.Removed || p.Payee == self:
		reason = policy.PayeeNotAllowed
	case p.PolicyVersion != j.PolicyVersion:
		reason = StalePolicy
	case p.Amount > j.Deposited-j.Spent:
		reason = policy.JobUnderfunded
	}
	if reason != "" {
		release(j, p, Rejected, reason, caller, now)
		return Rejected, reason
	}
	// The rate window counts coins when they leave, so the hold is moved to
	// now. If the window has no room yet, the payment stays held and can be
	// approved again before it expires; nothing changes.
	if j.Params.WindowSecs > 0 {
		recent, d := policy.Recount(policy.WindowFor(j.Params, j.recent()), p.At, p.Amount, now)
		if !d.OK() {
			chain.Emit("ApprovalDeferred", "job", idStr(id), "seq", strconv.FormatUint(p.Seq, 10),
				"approver", caller.String(), "reason", d.Reason)
			return Pending, d.Reason
		}
		j.setRecent(recent)
	}

	j.Reserved -= p.Amount
	j.Spent += p.Amount
	ag.Spent += p.Amount
	j.Pending.Remove(pad(p.Seq))
	p.State, p.DecidedBy, p.DecidedAt = Paid, caller, now
	chain.Emit("Paid", "job", idStr(id), "seq", strconv.FormatUint(p.Seq, 10),
		"agent", p.Agent.String(), "payee", p.Payee.String(), "amount", strconv.FormatInt(p.Amount, 10),
		"approver", caller.String())
	send(cur, p.Payee, p.Amount)
	return Paid, ""
}

// Reject refuses a held payment and releases its reservation.
func Reject(cur realm, id uint64, agent address, op string) {
	caller, _ := enter(cur)
	j := mustJob(id)
	if !j.isApprover(caller) {
		panic("tamias: not an approver for this job")
	}
	release(j, mustPending(j, agent, op), Rejected, RejectedByApprover, caller, time.Now().Unix())
}

// Expire lets anyone release a held payment whose approval time ran out.
func Expire(cur realm, id uint64, agent address, op string) {
	caller, _ := enter(cur)
	j := mustJob(id)
	p := mustPending(j, agent, op)
	now := time.Now().Unix()
	if now < p.ExpiresAt {
		panic("tamias: approval time has not run out")
	}
	release(j, p, Expired, ApprovalExpired, caller, now)
}

// release undoes a reservation: limits, category, window and job totals get
// the amount back (Bursar JV-05).
func release(j *Job, p *Payment, state, reason string, by address, now int64) {
	j.Reserved -= p.Amount
	if ag := j.agent(p.Agent); ag != nil {
		ag.Lim.Used -= p.Amount
	}
	if c := j.category(p.Category); c != nil {
		c.Lim.Used -= p.Amount
	}
	// Only touch the window if this reservation's entry is still live. Once
	// it has aged out, every entry with the same time has too, so Release
	// can never remove a different spend by mistake.
	// A hold made before the last window reset has no entry left, and
	// removing a look-alike would undercount the window.
	if j.Params.WindowSecs > 0 && now-p.At < j.Params.WindowSecs && p.Seq > j.WindowResetSeq {
		r, _ := policy.Release(j.recent(), p.At, p.Amount)
		j.setRecent(r)
	}
	j.Pending.Remove(pad(p.Seq))
	p.State, p.Reason, p.DecidedBy, p.DecidedAt = state, reason, by, now
	chain.Emit("Released", "job", idStr(j.ID), "seq", strconv.FormatUint(p.Seq, 10), "state", state, "reason", reason)
}

// SpawnHelper lets an agent with canDelegate create a helper whose limit is
// carved out of its own. Carving is strict: the parent's room shrinks by the
// helper's whole limit, so helpers can never be promised more than the
// parent has.
func SpawnHelper(cur realm, id uint64, helper address, limit int64, canDelegate bool, label string) {
	caller, self := enter(cur)
	j := mustJob(id)
	if j.Status != Active {
		panic("tamias: " + policy.JobNotActive)
	}
	if j.ExpiresAt != 0 && time.Now().Unix() >= j.ExpiresAt {
		panic("tamias: " + policy.JobExpired)
	}
	parent := j.agent(caller)
	if parent == nil || j.revoked(parent) {
		panic("tamias: only an active agent of this job can spawn helpers")
	}
	if !parent.CanDelegate {
		panic("tamias: this agent may not delegate")
	}
	mustParty(helper, self, "agent")
	mustText(label, maxText, "label")
	if helper == j.Owner || j.agent(helper) != nil {
		panic("tamias: helper must be a new address")
	}
	if msg := policy.Carve(parent.Lim, limit, parent.Depth+1); msg != "" {
		panic("tamias: " + msg)
	}
	parent.Lim.Used += limit
	parent.Children = append(parent.Children, helper)
	j.Agents.Set(helper.String(), &Agent{
		Addr: helper, Parent: caller, Depth: parent.Depth + 1,
		Lim: policy.Limit{Max: limit}, CanDelegate: canDelegate, Label: label,
	})
	chain.Emit("HelperSpawned", "job", idStr(id), "parent", caller.String(), "helper", helper.String(),
		"limit", strconv.FormatInt(limit, 10))
}
