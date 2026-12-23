package susucircle

import (
	"chain"
	"chain/runtime/unsafe"

	susu "gno.land/p/g1zhfyrt7m9zcehhr6peuvnwms5u78gne0udfgxz/susucircle/v1"
)

// Invite puts addr on an invite-only circle's list, so they can Join. Only
// the organiser can invite, and only while the circle is still open.
func Invite(cur realm, id uint64, addr address) {
	who := caller(cur)
	must(susu.CheckNoPayment(unsafe.OriginSend()))
	c := mustInviteList(who, id)

	if !addr.IsValid() {
		panic(susu.ErrBadAddress)
	}
	if c.memberIndex(addr) >= 0 {
		panic(ErrAlreadyMember)
	}
	if c.isInvited(addr) {
		panic(susu.ErrAlreadyInvited)
	}
	if len(c.invited) >= susu.MaxInvites {
		panic(susu.ErrTooManyInvites)
	}
	next := make([]address, len(c.invited), len(c.invited)+1)
	copy(next, c.invited)
	c.invited = append(next, addr)
	chain.Emit("Invited", "id", c.num(), "member", addr.String())
}

// Uninvite takes addr off the list. Someone who already took a seat keeps
// it; use this before they join.
func Uninvite(cur realm, id uint64, addr address) {
	who := caller(cur)
	must(susu.CheckNoPayment(unsafe.OriginSend()))
	c := mustInviteList(who, id)

	if c.memberIndex(addr) >= 0 {
		panic(ErrAlreadyMember)
	}
	next := make([]address, 0, len(c.invited))
	for _, a := range c.invited {
		if a != addr {
			next = append(next, a)
		}
	}
	if len(next) == len(c.invited) {
		panic(susu.ErrNotOnList)
	}
	c.invited = next
	chain.Emit("Uninvited", "id", c.num(), "member", addr.String())
}

// mustInviteList checks that who may edit circle id's invite list.
func mustInviteList(who address, id uint64) *circle {
	c := mustGetCircle(id)
	if who != c.organiser {
		panic(ErrNotOrganiser)
	}
	if !c.inviteOnly {
		panic(susu.ErrNotInviteOnly)
	}
	if c.status != susu.StatusOpen {
		panic(susu.ErrNotOpen)
	}
	return c
}
