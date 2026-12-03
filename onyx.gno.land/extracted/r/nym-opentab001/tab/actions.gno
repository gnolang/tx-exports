package tab

import (
	"chain"
	"time"

	"gno.land/p/nt/avl/v0"
)

// ===================================================================
// Owner side: open, fund, set rules, approve, freeze, close.
// ===================================================================

// OpenTab opens a tab for `agent`, funded with the GNOT sent along with
// the call. Amounts are in ugnot (1 GNOT = 1,000,000 ugnot); 0 switches
// a limit off. expiresInHours = 0 means the tab never expires. New tabs
// only pay allowlisted payees and freeze after 3 refusals in a row; both
// can be changed later. Returns the new tab's id.
func OpenTab(cur realm, agent address, label string, maxPerPayment, dailyLimit, askAbove, expiresInHours int64) uint64 {
	deposit := received("OpenTab", cur)
	owner := cur.Previous().Address()
	if !agent.IsValid() {
		panic("agent address is not valid")
	}
	if agent == owner {
		panic("give the agent its own key; it should not share the owner's wallet")
	}
	validLimits(maxPerPayment, dailyLimit, askAbove, expiresInHours)

	nextID++
	t := &Tab{
		ID:            nextID,
		Label:         clip(label, maxLabelLen),
		Owner:         owner,
		Agent:         agent,
		Balance:       deposit,
		FeeBps:        feeBps,
		MaxPerPayment: maxPerPayment,
		DailyLimit:    dailyLimit,
		AskAbove:      askAbove,
		Tripwire:      3,
		payees:        avl.NewTree(),
		pending:       avl.NewTree(),
		log:           avl.NewTree(),
		CreatedAt:     now(),
	}
	if t.Label == "" {
		t.Label = "Tab " + uitoa(t.ID)
	}
	if expiresInHours > 0 {
		t.ExpiresAt = now().Add(time.Duration(expiresInHours) * time.Hour)
	}
	tabs.Set(pad(t.ID), t)
	byOwner.Set(owner.String()+"/"+pad(t.ID), true)
	byAgent.Set(agent.String()+"/"+pad(t.ID), true)

	t.addLog(KindOpened, deposit, "", "", "opened with "+gnot(deposit)+"; agent "+agent.String())
	chain.Emit("TabOpened", "id", uitoa(t.ID), "owner", owner.String(), "agent", agent.String(), "deposit", itoa(deposit))
	return t.ID
}

// TopUp adds the GNOT sent with the call to a tab. Anyone may top up a
// tab; only the owner can take money out.
func TopUp(cur realm, id uint64) {
	amount := received("TopUp", cur)
	if amount <= 0 {
		panic("send some ugnot to top up")
	}
	t := getTab(id)
	mustOpen(t)
	t.Balance += amount
	t.addLog(KindFunded, amount, "", "", "topped up by "+cur.Previous().Address().String())
	chain.Emit("TabFunded", "id", uitoa(id), "amount", itoa(amount))
}

// SetLimits changes a tab's spending rules. 0 switches a limit off.
func SetLimits(cur realm, id uint64, maxPerPayment, dailyLimit, askAbove int64) {
	t := getTab(id)
	mustOwner(t, cur.Previous().Address())
	mustOpen(t)
	validLimits(maxPerPayment, dailyLimit, askAbove, 0)
	t.MaxPerPayment = maxPerPayment
	t.DailyLimit = dailyLimit
	t.AskAbove = askAbove
	t.addLog(KindRules, 0, "", "", "max "+limitText(maxPerPayment)+", 24h "+limitText(dailyLimit)+", ask above "+limitText(askAbove))
	chain.Emit("TabRules", "id", uitoa(id))
}

// SetExpiry makes the tab stop paying `hours` from now. 0 = never.
func SetExpiry(cur realm, id uint64, hours int64) {
	t := getTab(id)
	mustOwner(t, cur.Previous().Address())
	mustOpen(t)
	if hours < 0 {
		panic("hours cannot be negative")
	}
	if hours == 0 {
		t.ExpiresAt = time.Time{}
		t.addLog(KindRules, 0, "", "", "expiry removed")
	} else {
		t.ExpiresAt = now().Add(time.Duration(hours) * time.Hour)
		t.addLog(KindRules, 0, "", "", "expires "+t.ExpiresAt.UTC().Format(time.RFC3339))
	}
}

// SetTripwire sets how many refused payments in a row freeze the tab.
// 0 switches the tripwire off.
func SetTripwire(cur realm, id uint64, strikes int) {
	t := getTab(id)
	mustOwner(t, cur.Previous().Address())
	mustOpen(t)
	if strikes < 0 || strikes > 100 {
		panic("tripwire must be between 0 and 100")
	}
	t.Tripwire = strikes
	t.addLog(KindRules, 0, "", "", "tripwire set to "+itoa(int64(strikes)))
}

// SetAnyPayee lets the agent pay any address (true) or only allowlisted
// payees (false, the default).
func SetAnyPayee(cur realm, id uint64, any bool) {
	t := getTab(id)
	mustOwner(t, cur.Previous().Address())
	mustOpen(t)
	t.AnyPayee = any
	if any {
		t.addLog(KindRules, 0, "", "", "allowlist OFF: the agent may pay any address")
	} else {
		t.addLog(KindRules, 0, "", "", "allowlist ON: approved payees only")
	}
}

// AllowPayee adds an address the agent is allowed to pay.
func AllowPayee(cur realm, id uint64, payee address, name string) {
	t := getTab(id)
	mustOwner(t, cur.Previous().Address())
	mustOpen(t)
	if !payee.IsValid() {
		panic("payee address is not valid")
	}
	if payee == t.Agent {
		panic("the agent cannot be its own payee")
	}
	if !t.payees.Has(payee.String()) && t.payees.Size() >= maxPayees {
		panic("allowlist is full")
	}
	name = clip(name, maxNameLen)
	if name == "" {
		name = "unnamed"
	}
	t.payees.Set(payee.String(), name)
	t.addLog(KindPayee, 0, payee, "", "allowed: "+name)
}

// RemovePayee takes an address off the allowlist.
func RemovePayee(cur realm, id uint64, payee address) {
	t := getTab(id)
	mustOwner(t, cur.Previous().Address())
	if _, ok := t.payees.Remove(payee.String()); !ok {
		panic("not on the allowlist")
	}
	t.addLog(KindPayee, 0, payee, "", "removed from allowlist")
}

// SetAgent hands the tab to a new agent key, for example after a leak.
func SetAgent(cur realm, id uint64, agent address) {
	t := getTab(id)
	mustOwner(t, cur.Previous().Address())
	mustOpen(t)
	if !agent.IsValid() || agent == t.Owner {
		panic("invalid agent address")
	}
	byAgent.Remove(t.Agent.String() + "/" + pad(t.ID))
	t.Agent = agent
	t.Strikes = 0
	byAgent.Set(agent.String()+"/"+pad(t.ID), true)
	t.payees.Remove(agent.String())
	t.addLog(KindAgent, 0, agent, "", "new agent key")
}

// Freeze stops every payment until the owner unfreezes the tab. Both the
// owner and the agent can pull this brake; an agent that suspects it has
// been tricked is expected to.
func Freeze(cur realm, id uint64, reason string) {
	t := getTab(id)
	caller := cur.Previous().Address()
	if caller != t.Owner && caller != t.Agent {
		panic("only the owner or the agent can freeze this tab")
	}
	mustOpen(t)
	reason = clip(reason, maxMemoLen)
	if reason == "" {
		reason = "kill switch"
	}
	who := "owner"
	if caller == t.Agent {
		who = "agent"
	}
	freeze(t, who+": "+reason)
}

// Unfreeze re-opens a frozen tab. Owner only.
func Unfreeze(cur realm, id uint64) {
	t := getTab(id)
	mustOwner(t, cur.Previous().Address())
	mustOpen(t)
	if !t.Frozen {
		panic("tab is not frozen")
	}
	t.Frozen = false
	t.FrozenReason = ""
	t.Strikes = 0
	t.addLog(KindUnfrozen, 0, "", "", "unfrozen by owner")
	chain.Emit("TabUnfrozen", "id", uitoa(id))
}

// Approve pays a request that was waiting for the owner.
func Approve(cur realm, id uint64, request uint64) {
	t := getTab(id)
	mustOwner(t, cur.Previous().Address())
	mustOpen(t)
	r := takeRequest(t, request)
	t.Reserved -= r.Amount + r.Fee
	payout(t, r.To, r.Amount, r.Fee, cur)
	t.addLog(KindApproved, r.Amount, r.To, r.Memo, "request #"+uitoa(r.ID)+" approved by owner")
	chain.Emit("TabApproved", "id", uitoa(id), "request", uitoa(r.ID))
}

// Reject drops a request and puts the money back on the tab.
func Reject(cur realm, id uint64, request uint64) {
	t := getTab(id)
	mustOwner(t, cur.Previous().Address())
	r := takeRequest(t, request)
	t.Reserved -= r.Amount + r.Fee
	t.Balance += r.Amount + r.Fee
	// Give the 24h room back only if the request belongs to this window.
	if !r.At.Before(t.WindowStart) {
		t.WindowSpent -= r.Amount
		if t.WindowSpent < 0 {
			t.WindowSpent = 0
		}
	}
	t.addLog(KindRejected, r.Amount, r.To, r.Memo, "request #"+uitoa(r.ID)+" rejected by owner")
	chain.Emit("TabRejected", "id", uitoa(id), "request", uitoa(r.ID))
}

// Withdraw sends unspent GNOT back to the owner.
func Withdraw(cur realm, id uint64, amount int64) {
	t := getTab(id)
	mustOwner(t, cur.Previous().Address())
	if amount <= 0 || amount > t.Balance {
		panic("can withdraw between 1 ugnot and " + gnot(t.Balance))
	}
	t.Balance -= amount
	send(t.Owner, amount, cur)
	t.addLog(KindWithdrawn, amount, t.Owner, "", "withdrawn by owner")
	chain.Emit("TabWithdrawn", "id", uitoa(id), "amount", itoa(amount))
}

// Close refunds everything, including pending requests, and shuts the tab
// for good.
func Close(cur realm, id uint64) {
	t := getTab(id)
	mustOwner(t, cur.Previous().Address())
	mustOpen(t)
	refund := t.Balance + t.Reserved
	t.Balance = 0
	t.Reserved = 0
	t.pending = avl.NewTree()
	t.Closed = true
	t.Frozen = true
	t.FrozenReason = "closed"
	send(t.Owner, refund, cur)
	t.addLog(KindClosed, refund, t.Owner, "", "closed; "+gnot(refund)+" refunded")
	chain.Emit("TabClosed", "id", uitoa(id), "refund", itoa(refund))
}

// ===================================================================
// Agent side.
// ===================================================================

// Pay is the only way an agent spends. It returns one line:
//
//	PAID: ...            the payment went through
//	NEEDS APPROVAL: ...  it is waiting for the owner (request #N)
//	BLOCKED: ...         a rule refused it; nothing was sent
//
// A refused payment does not panic: it is recorded on the tab's public
// log, counts as a strike, and enough strikes in a row freeze the tab.
func Pay(cur realm, id uint64, to address, amount int64, memo string) string {
	t := getTab(id)
	if cur.Previous().Address() != t.Agent {
		panic("only this tab's agent can pay from it")
	}
	if amount <= 0 {
		panic("amount must be positive (in ugnot)")
	}
	memo = clip(memo, maxMemoLen)
	at := now()
	t.rollWindow(at)

	verdict, rule, reason := check(t, to, amount, at)
	fee := feeFor(amount, t.FeeBps)

	switch verdict {
	case VerdictBlock:
		return refuse(t, to, amount, memo, rule, reason)
	case VerdictAsk:
		t.nextReq++
		r := &Request{ID: t.nextReq, To: to, Amount: amount, Fee: fee, Memo: memo, At: at}
		t.pending.Set(pad(r.ID), r)
		t.Balance -= amount + fee
		t.Reserved += amount + fee
		t.WindowSpent += amount // a queued payment still counts toward 24h
		t.Strikes = 0
		t.addLog(KindQueued, amount, to, memo, "request #"+uitoa(r.ID)+": "+reason)
		chain.Emit("TabNeedsApproval", "id", uitoa(id), "request", uitoa(r.ID), "to", to.String(), "amount", itoa(amount))
		return "NEEDS APPROVAL: request #" + uitoa(r.ID) + " for " + gnot(amount) + " is waiting for the owner"
	}

	t.Balance -= amount + fee
	t.WindowSpent += amount
	t.Strikes = 0
	payout(t, to, amount, fee, cur)
	t.addLog(KindPaid, amount, to, memo, "")
	return "PAID: " + gnot(amount) + " to " + payeeName(t, to) + " (" + to.String() + "); " + gnot(t.Balance) + " left on tab " + uitoa(id)
}

func refuse(t *Tab, to address, amount int64, memo, rule, reason string) string {
	t.Strikes++
	t.BlockedCount++
	totalBlocked++
	t.addLog(KindBlocked, amount, to, memo, reason)
	addFeed(t, to, amount, reason, memo)
	chain.Emit("TabBlocked", "id", uitoa(t.ID), "rule", rule, "to", to.String(), "amount", itoa(amount))

	out := "BLOCKED: " + reason + ". Nothing was sent."
	// RULE:tripwire
	if t.Tripwire > 0 && !t.Frozen && t.Strikes >= t.Tripwire {
		totalTrips++
		freeze(t, "tripwire: "+itoa(int64(t.Strikes))+" refused payments in a row")
		out += " Tripwire: the tab is now frozen until the owner reviews it."
	}
	return out
}

func freeze(t *Tab, reason string) {
	t.Frozen = true
	t.FrozenReason = reason
	t.addLog(KindFrozen, 0, "", "", reason)
	chain.Emit("TabFrozen", "id", uitoa(t.ID), "reason", reason)
}

func payout(t *Tab, to address, amount, fee int64, rlm realm) {
	send(to, amount, rlm)
	if fee > 0 {
		send(treasury, fee, rlm)
	}
	t.TotalPaid += amount
	t.TotalFees += fee
	t.PaidCount++
	totalPaid += amount
	totalFees += fee
	chain.Emit("TabPaid", "id", uitoa(t.ID), "to", to.String(), "amount", itoa(amount), "fee", itoa(fee))
}

func takeRequest(t *Tab, request uint64) *Request {
	v, ok := t.pending.Remove(pad(request))
	if !ok {
		panic("no pending request #" + uitoa(request))
	}
	return v.(*Request)
}

func payeeName(t *Tab, to address) string {
	if v := t.payees.Get(to.String()); v != nil {
		return v.(string)
	}
	return "unlisted payee"
}

func validLimits(maxPerPayment, dailyLimit, askAbove, hours int64) {
	if maxPerPayment < 0 || dailyLimit < 0 || askAbove < 0 || hours < 0 {
		panic("limits cannot be negative")
	}
	if hours > 24*365 {
		panic("expiry can be at most a year away")
	}
}

func limitText(v int64) string {
	if v <= 0 {
		return "off"
	}
	return gnot(v)
}

// ===================================================================
// Admin: the fee and where it goes. Bounded by MaxFeeBps.
// ===================================================================

// SetFee changes the fee for tabs opened from now on (basis points).
func SetFee(cur realm, bps int64) {
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
	if bps < 0 || bps > MaxFeeBps {
		panic("fee must be between 0 and 100 bps")
	}
	feeBps = bps
}

// SetTreasury changes where fees are sent.
func SetTreasury(cur realm, to address) {
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
	if !to.IsValid() {
		panic("invalid address")
	}
	treasury = to
}

// TransferAdmin hands over the admin role.
func TransferAdmin(cur realm, to address) {
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
	if !to.IsValid() {
		panic("invalid address")
	}
	admin = to
}
