package tamias

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/g1n8f297w44ej6n60g39kvrqzt6xmxz6a60ut97j/tamias/policy/v2"
)

func params(budget, perTxCap, windowMax, windowSecs int64, windowCount int, approvalMode string, threshold int64) policy.Params {
	p := policy.Params{
		Budget: budget, PerTxCap: perTxCap, WindowMax: windowMax, WindowSecs: windowSecs,
		WindowCount: windowCount, ApprovalMode: approvalMode, Threshold: threshold,
	}
	if msg := policy.ValidateParams(p); msg != "" {
		panic("tamias: " + msg)
	}
	return p
}

func idStr(id uint64) string { return strconv.FormatUint(id, 10) }

// OpenJob creates a job owned by the caller and returns its id. The realm
// assigns ids, so nobody can squat one (Bursar F-02). expiresAt is unix
// seconds, 0 for none. approvalMode is "never", "above" or "always".
func OpenJob(cur realm, title string, budget, perTxCap, windowMax, windowSecs int64, windowCount int,
	approvalMode string, threshold, expiresAt int64,
) uint64 {
	caller, _ := enter(cur)
	mustText(title, maxText, "title")
	now := time.Now().Unix()
	if expiresAt != 0 && expiresAt <= now {
		panic("tamias: expiry must be in the future")
	}
	nextID++
	j := &Job{
		ID: nextID, Owner: caller, Title: title, Status: Active, Created: now, ExpiresAt: expiresAt,
		Params:       params(budget, perTxCap, windowMax, windowSecs, windowCount, approvalMode, threshold),
		ApprovalSecs: defaultApprovalSecs, PolicyVersion: 1,
	}
	jobs.Set(pad(j.ID), j)
	byOwner.Set(caller.String()+"/"+pad(j.ID), j)
	chain.Emit("JobOpened", "job", idStr(j.ID), "owner", caller.String())
	return j.ID
}

// Fund adds the GNOT sent with this call to the caller's job. Only the
// owner can fund, only ugnot is accepted, and the amount credited is exactly
// what the chain moved with the call (Bursar F-01, F-06, F-09).
func Fund(cur realm, id uint64) {
	caller, _ := enter(cur)
	// OriginSend is shared by every realm in the call chain, so it is only
	// trusted when a user's MsgCall named Fund itself: AssertOriginCall
	// together with IsUserCall, as the stdlib asks (not IsUser, which also
	// accepts maketx-run code that could spend the envelope first).
	// In v1.8.0 AssertOriginCall already refuses MsgRun, so the IsUserCall
	// check cannot fail today and no test can reach it; it stays in case a
	// later release loosens AssertOriginCall (docs/SECURITY.md, case 2).
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("tamias: fund with a direct call from your own key")
	}
	j := mustJob(id)
	mustOwner(j, caller)
	mustOpen(j)
	sent := unsafe.OriginSend()
	for _, c := range sent {
		if c.Denom != denom {
			panic("tamias: only ugnot is accepted")
		}
	}
	amount := sent.AmountOf(denom)
	if amount <= 0 {
		panic("tamias: send ugnot with this call")
	}
	j.Deposited = addChecked(j.Deposited, amount)
	chain.Emit("Funded", "job", idStr(id), "amount", strconv.FormatInt(amount, 10))
}

// SetParams replaces the job's spending rules. Pending approvals made under
// the old rules can no longer be approved.
func SetParams(cur realm, id uint64, budget, perTxCap, windowMax, windowSecs int64, windowCount int,
	approvalMode string, threshold int64,
) {
	caller, _ := enter(cur)
	j := mustJob(id)
	mustOwner(j, caller)
	mustOpen(j)
	np := params(budget, perTxCap, windowMax, windowSecs, windowCount, approvalMode, threshold)
	if np.WindowSecs != j.Params.WindowSecs {
		// Entries kept under the old length mean something else now.
		j.setRecent(nil)
		j.WindowResetSeq = j.Seq
	}
	j.Params = np
	j.PolicyVersion++
	chain.Emit("ParamsSet", "job", idStr(id), "version", strconv.FormatUint(j.PolicyVersion, 10))
}

// SetExpiry sets when the job stops paying (unix seconds, 0 for never).
func SetExpiry(cur realm, id uint64, expiresAt int64) {
	caller, _ := enter(cur)
	j := mustJob(id)
	mustOwner(j, caller)
	mustOpen(j)
	if expiresAt != 0 && expiresAt <= time.Now().Unix() {
		panic("tamias: expiry must be in the future")
	}
	j.ExpiresAt = expiresAt
}

// SetApprovalWindow sets how long a pending payment waits for approval.
func SetApprovalWindow(cur realm, id uint64, secs int64) {
	caller, _ := enter(cur)
	j := mustJob(id)
	mustOwner(j, caller)
	mustOpen(j)
	if secs < minApprovalSecs || secs > maxApprovalSecs {
		panic("tamias: approval window must be between 1 minute and 30 days")
	}
	j.ApprovalSecs = secs
}

// AddAgent lets an address request payments from the job, up to limit.
func AddAgent(cur realm, id uint64, agent address, limit int64, canDelegate bool, label string) {
	caller, self := enter(cur)
	j := mustJob(id)
	mustOwner(j, caller)
	mustOpen(j)
	mustParty(agent, self, "agent")
	mustText(label, maxText, "label")
	if j.agent(agent) != nil {
		panic("tamias: agent already in this job")
	}
	if limit <= 0 || limit > j.Params.Budget {
		panic("tamias: agent limit must be positive and within the budget")
	}
	j.Agents.Set(agent.String(), &Agent{
		Addr: agent, Depth: 1, Lim: policy.Limit{Max: limit}, CanDelegate: canDelegate, Label: label,
	})
	chain.Emit("AgentAdded", "job", idStr(id), "agent", agent.String(), "limit", strconv.FormatInt(limit, 10))
}

// SetAgentLimit changes the limit of an agent the owner added. It cannot go
// below what the agent has already used or carved out for helpers.
func SetAgentLimit(cur realm, id uint64, agent address, limit int64) {
	caller, _ := enter(cur)
	j := mustJob(id)
	mustOwner(j, caller)
	mustOpen(j)
	a := j.agent(agent)
	if a == nil || a.Depth != 1 {
		panic("tamias: not an agent the owner added")
	}
	if limit < a.Lim.Used || limit > j.Params.Budget {
		panic("tamias: limit must cover what is used and stay within the budget")
	}
	a.Lim.Max = limit
}

// RevokeAgent stops an agent and every helper below it. The owner can
// revoke anyone; an agent can revoke helpers below it. Revocation is final
// and the revoked agent's limit is not handed back.
func RevokeAgent(cur realm, id uint64, agent address) {
	caller, _ := enter(cur)
	j := mustJob(id)
	mustOpen(j)
	a := j.agent(agent)
	if a == nil {
		panic("tamias: unknown agent")
	}
	if caller != j.Owner && !j.isAncestor(caller, a) {
		panic("tamias: only the owner or an agent above it can revoke")
	}
	a.Revoked = true
	chain.Emit("AgentRevoked", "job", idStr(id), "agent", agent.String(), "by", caller.String())
}

// AddPayee allows payments to an address, optionally under a category.
func AddPayee(cur realm, id uint64, payee address, category, label string) {
	caller, self := enter(cur)
	j := mustJob(id)
	mustOwner(j, caller)
	mustOpen(j)
	mustParty(payee, self, "payee")
	mustText(label, maxText, "label")
	if category != "" {
		mustName(category, "category")
		if j.category(category) == nil {
			j.Categories.Set(category, &Category{Name: category})
		}
	}
	if j.payee(payee) != nil {
		// Reviving or recategorising a payee is a rule change: held
		// payments made under the old rules can no longer be approved.
		j.PolicyVersion++
	}
	j.Payees.Set(payee.String(), &Payee{Addr: payee, Category: category, Label: label})
	chain.Emit("PayeeAdded", "job", idStr(id), "payee", payee.String(), "category", category)
}

// RemovePayee stops payments to an address. Pending approvals to it are
// rejected when someone tries to approve them.
func RemovePayee(cur realm, id uint64, payee address) {
	caller, _ := enter(cur)
	j := mustJob(id)
	mustOwner(j, caller)
	mustOpen(j)
	p := j.payee(payee)
	if p == nil {
		panic("tamias: unknown payee")
	}
	p.Removed = true
}

// SetCategory sets a category's budget. 0 removes the budget; usage is
// still tracked.
func SetCategory(cur realm, id uint64, name string, max int64) {
	caller, _ := enter(cur)
	j := mustJob(id)
	mustOwner(j, caller)
	mustOpen(j)
	mustName(name, "category")
	if max < 0 {
		panic("tamias: category budget cannot be negative")
	}
	c := j.category(name)
	if c == nil {
		c = &Category{Name: name}
		j.Categories.Set(name, c)
	}
	c.Lim.Max = max
	j.PolicyVersion++
}

// AddApprover lets another address, a person or a realm such as a DAO,
// approve or reject held payments. The owner is always an approver.
func AddApprover(cur realm, id uint64, approver address) {
	caller, self := enter(cur)
	j := mustJob(id)
	mustOwner(j, caller)
	mustOpen(j)
	mustParty(approver, self, "approver")
	if j.isApprover(approver) {
		panic("tamias: already an approver")
	}
	if len(j.Approvers) >= maxApprovers {
		panic("tamias: too many approvers")
	}
	j.Approvers = append(j.Approvers, approver)
}

func RemoveApprover(cur realm, id uint64, approver address) {
	caller, _ := enter(cur)
	j := mustJob(id)
	mustOwner(j, caller)
	mustOpen(j)
	for i, x := range j.Approvers {
		if x == approver {
			j.Approvers = append(j.Approvers[:i:i], j.Approvers[i+1:]...)
			return
		}
	}
	panic("tamias: not an approver")
}

// Pause stops all payments and approvals until Resume.
func Pause(cur realm, id uint64) {
	caller, _ := enter(cur)
	j := mustJob(id)
	mustOwner(j, caller)
	mustOpen(j)
	j.Status = Paused
	chain.Emit("Paused", "job", idStr(id))
}

func Resume(cur realm, id uint64) {
	caller, _ := enter(cur)
	j := mustJob(id)
	mustOwner(j, caller)
	mustOpen(j)
	j.Status = Active
	chain.Emit("Resumed", "job", idStr(id))
}

// Close ends the job: every pending payment is rejected and the unspent
// deposit goes back to the owner. It always works, even when paused.
func Close(cur realm, id uint64) {
	caller, _ := enter(cur)
	j := mustJob(id)
	mustOwner(j, caller)
	mustOpen(j)
	var keys []string
	j.Pending.Iterate("", "", func(k string, _ any) bool {
		keys = append(keys, k)
		return false
	})
	now := time.Now().Unix()
	for _, k := range keys {
		release(j, j.Payments.Get(k).(*Payment), Rejected, JobClosedReason, caller, now)
	}
	refund := j.owed()
	j.Refunded += refund
	j.Status = Closed
	chain.Emit("Closed", "job", idStr(id), "refund", strconv.FormatInt(refund, 10))
	send(cur, j.Owner, refund)
}
