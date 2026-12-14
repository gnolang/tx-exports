// Package kinlock is a family money pot that voice-clone scammers can't drain.
//
// Three rules:
//  1. Money only ever goes to a member's own registered wallet. There is no
//     function that takes a recipient address.
//  2. Only a member's own key can ask for money. Large requests wait through a
//     cool-off and need approval from another member; anyone can veto or freeze.
//  3. Anyone can ask a member to "prove it's you": the real person confirms by
//     signing with their wallet, which a cloned voice cannot do.
package kinlock

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1ysmk55202gxjkzxvgv8gzkdkm8a6axfzc4qe8x/kinlock/policy/v1"
)

// caller verifies the realm token and returns the immediate caller.
func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	return cur.Previous().Address()
}

// userCaller is caller, restricted to direct user transactions. Used where
// attached coins are read: a realm in the middle could otherwise claim a
// user's OriginSend as its own deposit.
func userCaller(cur realm) address {
	addr := caller(cur)
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	return addr
}

// ---------------------------------------------------------------------------
// Circles and members

// CreateCircle creates a circle with a preset policy ("default" or "demo").
// The caller becomes its admin. Returns the circle id.
func CreateCircle(cur realm, name, handle, preset string) uint64 {
	var p policy.Policy
	switch preset {
	case "", "default":
		p = policy.Default()
	case "demo":
		p = policy.Demo()
	default:
		panic("unknown preset: use default or demo")
	}
	return createCircle(cur, name, handle, p)
}

// CreateCircleCustom creates a circle with explicit rules. Amounts in ugnot,
// durations in seconds.
func CreateCircleCustom(cur realm, name, handle string, smallLimit, dailyCap int64, approvals int,
	coolOffSec, govCoolOffSec, addrChangeSec, checkTTLSec, freezeSec int64) uint64 {
	p := policy.Policy{
		SmallLimit:           smallLimit,
		DailyCap:             dailyCap,
		ApprovalsRequired:    approvals,
		CoolOff:              seconds(coolOffSec),
		GovCoolOff:           seconds(govCoolOffSec),
		AddressChangeCoolOff: seconds(addrChangeSec),
		CheckTTL:             seconds(checkTTLSec),
		FreezeDuration:       seconds(freezeSec),
	}
	return createCircle(cur, name, handle, p)
}

func seconds(s int64) time.Duration {
	if s < 0 || s > int64(policy.MaxCoolOff/time.Second) {
		panic("duration out of range")
	}
	return time.Duration(s) * time.Second
}

func createCircle(cur realm, name, handle string, p policy.Policy) uint64 {
	addr := caller(cur)
	if !validName(name) {
		panic("invalid circle name")
	}
	if !validHandle(handle) {
		panic("invalid handle: use 1-32 of a-z 0-9 - _")
	}
	if err := p.Validate(); err != nil {
		panic(err.Error())
	}
	now := time.Now()
	nextCircleID++
	c := &Circle{
		ID:          nextCircleID,
		Name:        name,
		CreatedAt:   now,
		SetupUntil:  now.Add(SetupWindow),
		Policy:      p,
		Members:     avl.NewTree(),
		MembersByID: avl.NewTree(),
		Invites:     avl.NewTree(),
		Requests:    avl.NewTree(),
		Checks:      avl.NewTree(),
	}
	circles.Set(padID(c.ID), c)
	addMember(c, addr, handle, RoleAdmin, now)
	addLog(c, now, handle, "created the circle")
	chain.Emit("CircleCreated", "circle", idStr(c.ID), "admin", addr.String())
	return c.ID
}

// EndSetup closes the setup window early. After setup, every new member needs
// another member's approval and a cool-off.
func EndSetup(cur realm, circleID uint64) {
	addr := caller(cur)
	c := mustCircle(circleID)
	m := mustMember(c, addr)
	if m.Role != RoleAdmin {
		panic("admin only")
	}
	now := time.Now()
	if !c.InSetup(now) {
		panic("setup already over")
	}
	c.SetupUntil = now
	addLog(c, now, m.Handle, "ended setup: new members now need approval")
}

// InviteMember lets addr join the circle under handle.
//
// During the setup window the admin's invite is usable at once. After that,
// any member may propose a new member; the proposal is a request that needs
// approvals and the governance cool-off before the invite becomes usable.
// Returns the request id, or 0 for a direct setup invite.
func InviteMember(cur realm, circleID uint64, newAddr address, handle string) uint64 {
	addr := caller(cur)
	c := mustCircle(circleID)
	m := mustMember(c, addr)
	if !newAddr.IsValid() {
		panic("invalid address")
	}
	if !validHandle(handle) {
		panic("invalid handle: use 1-32 of a-z 0-9 - _")
	}
	if _, ok := treeGet(c.Members, newAddr.String()); ok {
		panic("address already belongs to a member")
	}
	if inv, ok := treeGet(c.Invites, newAddr.String()); ok {
		existing := inv.(*Invite)
		if existing.Ready || existing.ReqID != 0 && mustRequest(c, existing.ReqID).StatusAt(time.Now()) == StatusPending {
			panic("address already invited")
		}
	}
	now := time.Now()

	if c.InSetup(now) && m.Role == RoleAdmin {
		c.Invites.Set(newAddr.String(), &Invite{Addr: newAddr, Handle: handle, Ready: true})
		addLog(c, now, m.Handle, ufmt.Sprintf("invited @%s (setup)", handle))
		chain.Emit("MemberInvited", "circle", idStr(c.ID), "addr", newAddr.String())
		return 0
	}

	r := newRequest(c, m, KindAddMember, now, c.Policy.GovCoolOff)
	r.NewAddr = newAddr
	r.NewHandle = handle
	c.Invites.Set(newAddr.String(), &Invite{Addr: newAddr, Handle: handle, ReqID: r.ID})
	addLog(c, now, m.Handle, ufmt.Sprintf("proposed adding @%s (request #%d)", handle, r.ID))
	chain.Emit("RequestCreated", "circle", idStr(c.ID), "request", idStr(r.ID), "kind", r.Kind.String())
	return r.ID
}

// Join accepts a ready invite. Only the invited wallet itself can join, which
// proves the new member controls that key.
func Join(cur realm, circleID uint64) {
	addr := caller(cur)
	c := mustCircle(circleID)
	v, ok := treeGet(c.Invites, addr.String())
	if !ok {
		panic("no invite for this address")
	}
	inv := v.(*Invite)
	if !inv.Ready {
		panic("invite is waiting for approval")
	}
	if _, ok := treeGet(c.Members, addr.String()); ok {
		panic("already a member")
	}
	now := time.Now()
	c.Invites.Remove(addr.String())
	addMember(c, addr, inv.Handle, RoleMember, now)
	addLog(c, now, inv.Handle, "joined")
	chain.Emit("MemberJoined", "circle", idStr(c.ID), "addr", addr.String())
}

// ---------------------------------------------------------------------------
// Money

// Deposit adds the ugnot attached to this transaction to the circle pot.
func Deposit(cur realm, circleID uint64) {
	addr := userCaller(cur) // attached coins are only meaningful in a direct user tx
	c := mustCircle(circleID)
	m := mustMember(c, addr)
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" {
		panic("send ugnot only")
	}
	amount := sent[0].Amount
	if amount <= 0 {
		panic("deposit must be positive")
	}
	nb, ok := policy.SafeAdd(c.Balance, amount)
	if !ok {
		panic("overflow")
	}
	nt, ok := policy.SafeAdd(totalBalance, amount)
	if !ok {
		panic("overflow")
	}
	c.Balance = nb
	totalBalance = nt
	now := time.Now()
	addLog(c, now, m.Handle, "deposited "+gnot(amount))
	chain.Emit("Deposit", "circle", idStr(c.ID), "amount", strconv.FormatInt(amount, 10))
}

// RequestWithdraw asks for amount ugnot, always paid to the caller's own
// registered wallet. Small amounts within the daily cap are paid at once;
// anything else becomes a pending request needing approvals and a cool-off.
// Returns the request id.
func RequestWithdraw(cur realm, circleID uint64, amount int64, reason string) uint64 {
	addr := caller(cur)
	c := mustCircle(circleID)
	m := mustMember(c, addr)
	if amount <= 0 {
		panic("amount must be positive")
	}
	if !validReason(reason) {
		panic("reason too long or has control characters")
	}
	now := time.Now()
	spent := policy.SpentInWindow(m.WindowStart, m.WindowSpent, now)

	if !c.Frozen(now) && c.Policy.IsFastPath(spent, amount) && c.Balance >= amount {
		r := newRequest(c, m, KindWithdraw, now, 0)
		r.Amount = amount
		r.Reason = reason
		r.Fast = true
		if policy.WindowExpired(m.WindowStart, now) {
			m.WindowStart = now
		}
		m.WindowSpent = spent + amount
		payout(cur, c, r, m, now)
		return r.ID
	}

	r := newRequest(c, m, KindWithdraw, now, c.Policy.CoolOff)
	r.Amount = amount
	r.Reason = reason
	addLog(c, now, m.Handle, ufmt.Sprintf("requested %s (request #%d)", gnot(amount), r.ID))
	chain.Emit("RequestCreated", "circle", idStr(c.ID), "request", idStr(r.ID), "kind", r.Kind.String())
	return r.ID
}

func newRequest(c *Circle, m *Member, kind ReqKind, now time.Time, wait time.Duration) *Request {
	c.NextReqID++
	r := &Request{
		ID:        c.NextReqID,
		Kind:      kind,
		Requester: m,
		CreatedAt: now,
		UnlockAt:  now.Add(wait),
		Approvals: avl.NewTree(),
		Status:    StatusPending,
	}
	c.Requests.Set(padID(r.ID), r)
	statRequests++
	return r
}

// payout pays r.Amount to the member's registered address. State is updated
// before coins move.
func payout(cur realm, c *Circle, r *Request, m *Member, now time.Time) {
	if c.Balance < r.Amount {
		panic("insufficient circle balance")
	}
	r.Status = StatusExecuted
	r.DoneAt = now
	c.Balance -= r.Amount
	totalBalance -= r.Amount
	statPaidOut += r.Amount
	how := "paid"
	if r.Fast {
		how = "fast-paid"
	}
	addLog(c, now, m.Handle, ufmt.Sprintf("%s %s to own wallet (request #%d)", how, gnot(r.Amount), r.ID))
	chain.Emit("Payout", "circle", idStr(c.ID), "request", idStr(r.ID), "to", m.Addr.String(),
		"amount", strconv.FormatInt(r.Amount, 10))

	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), m.Addr, chain.Coins{{"ugnot", r.Amount}})
}

// ---------------------------------------------------------------------------
// Approvals

// Approve records the caller's approval of another member's request.
func Approve(cur realm, circleID, reqID uint64) {
	addr := caller(cur)
	c := mustCircle(circleID)
	m := mustMember(c, addr)
	r := mustRequest(c, reqID)
	now := time.Now()
	if r.StatusAt(now) != StatusPending {
		panic("request is not pending")
	}
	if r.Requester.ID == m.ID {
		panic("cannot approve your own request")
	}
	if !canApprove(r, m) {
		panic("you cannot approve this request")
	}
	key := strconv.FormatUint(m.ID, 10)
	if r.Approvals.Has(key) {
		panic("already approved")
	}
	r.Approvals.Set(key, true)
	addLog(c, now, m.Handle, ufmt.Sprintf("approved request #%d", r.ID))
	chain.Emit("Approved", "circle", idStr(c.ID), "request", idStr(r.ID), "by", addr.String())
}

// Veto blocks another member's request for good.
func Veto(cur realm, circleID, reqID uint64) {
	addr := caller(cur)
	c := mustCircle(circleID)
	m := mustMember(c, addr)
	r := mustRequest(c, reqID)
	now := time.Now()
	if r.StatusAt(now) != StatusPending {
		panic("request is not pending")
	}
	if r.Requester.ID == m.ID {
		panic("use Cancel for your own request")
	}
	if r.Kind == KindRemoveMember && r.Target != nil && r.Target.ID == m.ID {
		panic("cannot veto your own removal")
	}
	r.Status = StatusVetoed
	r.VetoedBy = m
	r.DoneAt = now
	clearInvite(c, r)
	statVetoes++
	addLog(c, now, m.Handle, ufmt.Sprintf("vetoed request #%d", r.ID))
	chain.Emit("Vetoed", "circle", idStr(c.ID), "request", idStr(r.ID), "by", addr.String())
}

// Cancel withdraws the caller's own pending request.
func Cancel(cur realm, circleID, reqID uint64) {
	addr := caller(cur)
	c := mustCircle(circleID)
	m := mustMember(c, addr)
	r := mustRequest(c, reqID)
	now := time.Now()
	if r.Requester.ID != m.ID {
		panic("only the requester can cancel")
	}
	if r.StatusAt(now) != StatusPending {
		panic("request is not pending")
	}
	r.Status = StatusCancelled
	r.DoneAt = now
	clearInvite(c, r)
	addLog(c, now, m.Handle, ufmt.Sprintf("cancelled request #%d", r.ID))
	chain.Emit("Cancelled", "circle", idStr(c.ID), "request", idStr(r.ID))
}

func clearInvite(c *Circle, r *Request) {
	if r.Kind != KindAddMember {
		return
	}
	if v, ok := treeGet(c.Invites, r.NewAddr.String()); ok && v.(*Invite).ReqID == r.ID {
		c.Invites.Remove(r.NewAddr.String())
	}
}

// Execute carries out a pending request once it has enough approvals and its
// cool-off is over. Anyone may call it; it can only do what was approved.
func Execute(cur realm, circleID, reqID uint64) {
	caller(cur)
	c := mustCircle(circleID)
	r := mustRequest(c, reqID)
	now := time.Now()

	switch r.StatusAt(now) {
	case StatusPending:
	case StatusExpired:
		panic("request expired")
	default:
		panic("request is not pending")
	}
	if now.Before(r.UnlockAt) {
		panic("cool-off not over")
	}
	if countApprovals(c, r) < requiredApprovals(c, r) {
		panic("not enough approvals")
	}
	if !r.Requester.Active {
		panic("requester is no longer a member")
	}

	if r.Kind == KindWithdraw {
		if c.Frozen(now) {
			panic("circle is frozen")
		}
		payout(cur, c, r, r.Requester, now)
		return
	}
	applyGovernance(c, r, now)
}

// ---------------------------------------------------------------------------
// Freeze

// Freeze stops all payouts from the circle for the policy's freeze duration.
// Any member can freeze; it is the panic button.
func Freeze(cur realm, circleID uint64) {
	addr := caller(cur)
	c := mustCircle(circleID)
	m := mustMember(c, addr)
	now := time.Now()
	until := now.Add(c.Policy.FreezeDuration)
	if until.After(c.FrozenUntil) {
		c.FrozenUntil = until
	}
	addLog(c, now, m.Handle, "froze all payouts until "+c.FrozenUntil.UTC().Format("2006-01-02 15:04 UTC"))
	chain.Emit("Frozen", "circle", idStr(c.ID), "by", addr.String())
}

// ---------------------------------------------------------------------------
// Prove it's you

// StartCheck asks target to prove they are who the caller is talking to.
// Returns the check id; share the check page while on the call.
func StartCheck(cur realm, circleID uint64, target address) uint64 {
	addr := caller(cur)
	c := mustCircle(circleID)
	asker := mustMember(c, addr)
	t := mustMember(c, target)
	if t.ID == asker.ID {
		panic("cannot check yourself")
	}
	now := time.Now()
	c.NextCheckID++
	ch := &Check{
		ID:        c.NextCheckID,
		Asker:     asker,
		Target:    t,
		CreatedAt: now,
		ExpiresAt: now.Add(c.Policy.CheckTTL),
	}
	c.Checks.Set(padID(ch.ID), ch)
	addLog(c, now, asker.Handle, ufmt.Sprintf("asked @%s to prove it's them (check #%d)", t.Handle, ch.ID))
	chain.Emit("CheckStarted", "circle", idStr(c.ID), "check", idStr(ch.ID), "target", target.String())
	return ch.ID
}

// ConfirmCheck is signed by the check's target to prove it is really them.
func ConfirmCheck(cur realm, circleID, checkID uint64) {
	addr := caller(cur)
	c := mustCircle(circleID)
	ch := mustCheck(c, checkID)
	now := time.Now()
	if ch.Target.Addr != addr || !ch.Target.Active {
		panic("only the person being checked can confirm")
	}
	switch ch.StatusAt(now) {
	case CheckConfirmed:
		panic("already confirmed")
	case CheckExpired:
		panic("check expired")
	}
	ch.Confirmed = true
	ch.ConfirmedAt = now
	statChecksOK++
	addLog(c, now, ch.Target.Handle, ufmt.Sprintf("confirmed it's them (check #%d)", ch.ID))
	chain.Emit("CheckConfirmed", "circle", idStr(c.ID), "check", idStr(ch.ID))
}

// ---------------------------------------------------------------------------
// Read-only helpers

// Audit reports whether tracked balances are fully backed by the realm's coins.
func Audit() string {
	held := banker.NewReadonlyBanker().GetCoins(realmAddr()).AmountOf("ugnot")
	sum := int64(0)
	circles.Iterate("", "", func(_ string, v any) bool {
		sum += v.(*Circle).Balance
		return false
	})
	ok := sum == totalBalance && held >= totalBalance
	return ufmt.Sprintf("tracked=%d sum=%d held=%d ok=%t", totalBalance, sum, held, ok)
}

const realmPath = "gno.land/r/g1ysmk55202gxjkzxvgv8gzkdkm8a6axfzc4qe8x/kinlock/v1"

func realmAddr() address {
	return chain.PackageAddress(realmPath)
}

func idStr(id uint64) string {
	return strconv.FormatUint(id, 10)
}

// gnot formats ugnot as GNOT with up to 6 decimals.
func gnot(u int64) string {
	whole := u / 1_000_000
	frac := u % 1_000_000
	if frac == 0 {
		return ufmt.Sprintf("%d GNOT", whole)
	}
	s := ufmt.Sprintf("%06d", frac)
	for len(s) > 0 && s[len(s)-1] == '0' {
		s = s[:len(s)-1]
	}
	return ufmt.Sprintf("%d.%s GNOT", whole, s)
}
