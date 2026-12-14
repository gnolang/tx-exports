package kinlock

import (
	"chain"
	"time"

	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1ysmk55202gxjkzxvgv8gzkdkm8a6axfzc4qe8x/kinlock/policy/v1"
)

// Governance requests change who is in the circle or what the rules are. They
// are exactly what a scammer would try after failing to get money directly
// ("add my new wallet", "lower the limits"), so they all need approvals from
// other members and a cool-off, and every one shows up on the dashboard.

// ProposeRemove proposes removing target from the circle. The target cannot
// approve or veto their own removal, so one compromised member cannot block it.
func ProposeRemove(cur realm, circleID uint64, target address) uint64 {
	addr := caller(cur)
	c := mustCircle(circleID)
	m := mustMember(c, addr)
	t := mustMember(c, target)
	if activeMemberCount(c) <= 1 {
		panic("cannot remove the last member")
	}
	now := time.Now()
	r := newRequest(c, m, KindRemoveMember, now, c.Policy.GovCoolOff)
	r.Target = t
	addLog(c, now, m.Handle, ufmt.Sprintf("proposed removing @%s (request #%d)", t.Handle, r.ID))
	emitRequest(c, r)
	return r.ID
}

// ProposeChangeAddress proposes moving target's membership to a new wallet,
// e.g. after a lost phone. It waits the longest cool-off, and the old wallet
// can veto it: if the real person still has their key, they stop it.
func ProposeChangeAddress(cur realm, circleID uint64, target, newAddr address) uint64 {
	addr := caller(cur)
	c := mustCircle(circleID)
	m := mustMember(c, addr)
	t := mustMember(c, target)
	if !newAddr.IsValid() {
		panic("invalid address")
	}
	if _, ok := treeGet(c.Members, newAddr.String()); ok {
		panic("address already belongs to a member")
	}
	now := time.Now()
	r := newRequest(c, m, KindChangeAddress, now, c.Policy.AddressChangeCoolOff)
	r.Target = t
	r.NewAddr = newAddr
	addLog(c, now, m.Handle, ufmt.Sprintf("proposed moving @%s to a new wallet (request #%d)", t.Handle, r.ID))
	emitRequest(c, r)
	return r.ID
}

// ProposePolicy proposes new rules. Tightening waits the governance cool-off;
// loosening waits the longer address-change cool-off. Amounts in ugnot,
// durations in seconds.
func ProposePolicy(cur realm, circleID uint64, smallLimit, dailyCap int64, approvals int,
	coolOffSec, govCoolOffSec, addrChangeSec, checkTTLSec, freezeSec int64) uint64 {
	addr := caller(cur)
	c := mustCircle(circleID)
	m := mustMember(c, addr)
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
	if err := p.Validate(); err != nil {
		panic(err.Error())
	}
	now := time.Now()
	r := newRequest(c, m, KindChangePolicy, now, policy.ChangeCoolOff(c.Policy, p))
	r.NewPolicy = &p
	what := "tighten"
	if policy.Loosens(c.Policy, p) {
		what = "loosen"
	}
	addLog(c, now, m.Handle, ufmt.Sprintf("proposed to %s the rules (request #%d)", what, r.ID))
	emitRequest(c, r)
	return r.ID
}

// ProposeUnfreeze proposes lifting a freeze early. It needs approvals but no
// cool-off: the freeze itself already bought time.
func ProposeUnfreeze(cur realm, circleID uint64) uint64 {
	addr := caller(cur)
	c := mustCircle(circleID)
	m := mustMember(c, addr)
	now := time.Now()
	if !c.Frozen(now) {
		panic("circle is not frozen")
	}
	r := newRequest(c, m, KindUnfreeze, now, 0)
	addLog(c, now, m.Handle, ufmt.Sprintf("proposed unfreezing (request #%d)", r.ID))
	emitRequest(c, r)
	return r.ID
}

func emitRequest(c *Circle, r *Request) {
	chain.Emit("RequestCreated", "circle", idStr(c.ID), "request", idStr(r.ID), "kind", r.Kind.String())
}

// applyGovernance carries out an approved governance request. Changes that
// could help a thief (new members, new wallets, new rules) wait while frozen.
func applyGovernance(c *Circle, r *Request, now time.Time) {
	switch r.Kind {
	case KindAddMember, KindChangeAddress, KindChangePolicy:
		if c.Frozen(now) {
			panic("circle is frozen")
		}
	}

	switch r.Kind {
	case KindAddMember:
		if _, ok := treeGet(c.Members, r.NewAddr.String()); ok {
			panic("address already belongs to a member")
		}
		c.Invites.Set(r.NewAddr.String(), &Invite{Addr: r.NewAddr, Handle: r.NewHandle, Ready: true, ReqID: r.ID})
		addLog(c, now, r.Requester.Handle, ufmt.Sprintf("invite for @%s approved (request #%d)", r.NewHandle, r.ID))

	case KindRemoveMember:
		t := r.Target
		if !t.Active {
			panic("member already removed")
		}
		if activeMemberCount(c) <= 1 {
			panic("cannot remove the last member")
		}
		t.Active = false
		c.Members.Remove(t.Addr.String())
		unindexMember(t.Addr, c.ID)
		statMembers--
		addLog(c, now, r.Requester.Handle, ufmt.Sprintf("removed @%s (request #%d)", t.Handle, r.ID))

	case KindChangeAddress:
		t := r.Target
		if !t.Active {
			panic("member is no longer active")
		}
		if _, ok := treeGet(c.Members, r.NewAddr.String()); ok {
			panic("address already belongs to a member")
		}
		old := t.Addr
		c.Members.Remove(old.String())
		unindexMember(old, c.ID)
		t.Addr = r.NewAddr
		c.Members.Set(t.Addr.String(), t)
		indexMember(t.Addr, c.ID)
		addLog(c, now, r.Requester.Handle, ufmt.Sprintf("moved @%s to a new wallet (request #%d)", t.Handle, r.ID))

	case KindChangePolicy:
		if err := r.NewPolicy.Validate(); err != nil {
			panic(err.Error())
		}
		c.Policy = *r.NewPolicy
		addLog(c, now, r.Requester.Handle, ufmt.Sprintf("new rules in effect (request #%d)", r.ID))

	case KindUnfreeze:
		c.FrozenUntil = now
		addLog(c, now, r.Requester.Handle, ufmt.Sprintf("unfroze payouts (request #%d)", r.ID))

	default:
		panic("unsupported request kind")
	}
	r.Status = StatusExecuted
	r.DoneAt = now
	chain.Emit("Executed", "circle", idStr(c.ID), "request", idStr(r.ID), "kind", r.Kind.String())
}

// canApprove reports whether m's approval counts for r: active, not the
// requester, and not the member a removal is about.
func canApprove(r *Request, m *Member) bool {
	if !m.Active || m.ID == r.Requester.ID {
		return false
	}
	if r.Kind == KindRemoveMember && r.Target != nil && m.ID == r.Target.ID {
		return false
	}
	return true
}

// requiredApprovals caps the policy's approval count at the number of members
// who could approve this request.
func requiredApprovals(c *Circle, r *Request) int {
	eligible := 0
	c.MembersByID.Iterate("", "", func(_ string, v any) bool {
		if canApprove(r, v.(*Member)) {
			eligible++
		}
		return false
	})
	if c.Policy.ApprovalsRequired < eligible {
		return c.Policy.ApprovalsRequired
	}
	return eligible
}
