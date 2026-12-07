package susucircle

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"

	susu "gno.land/p/g1zhfyrt7m9zcehhr6peuvnwms5u78gne0udfgxz/susucircle/v1"
)

// privateCircle is a 3-seat invite-only circle organised by Ama.
func privateCircle(cur realm, t *testing.T) uint64 {
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	return CreateCircle(cross(cur), "Family only", 3, contribution, testRoundMinutes, true)
}

func invite(cur realm, by address, id uint64, addr address) {
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(by))
	Invite(cross(cur), id, addr)
}

func TestInviteOnlyJoin(cur realm, t *testing.T) {
	reset()
	id := privateCircle(cur, t)
	urequire.True(t, IsInviteOnly(id))

	// Not on the list: refused.
	testing.SetRealm(testing.NewUserRealm(kofi))
	uassert.AbortsWithMessage(t, cur, susu.ErrNotInvited.Error(), func() { Join(cross(cur), id) })

	invite(cur, ama, id, kofi)
	invite(cur, ama, id, esi)
	assertMembers(t, Invited(id), kofi, esi)

	testing.SetRealm(testing.NewUserRealm(kofi))
	Join(cross(cur), id)
	// Yaw is still not invited, even though seats are free.
	testing.SetRealm(testing.NewUserRealm(yaw))
	uassert.AbortsWithMessage(t, cur, susu.ErrNotInvited.Error(), func() { Join(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(esi))
	Join(cross(cur), id)

	assertMembers(t, Members(id), ama, kofi, esi)
	_, status, _, _, _, _, _ := CircleInfo(id)
	uassert.Equal(t, "active", status)

	// The list is frozen once the circle starts.
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	uassert.AbortsWithMessage(t, cur, susu.ErrNotOpen.Error(), func() { Invite(cross(cur), id, yaw) })

	// An invite-only circle runs exactly like a public one.
	for _, m := range []address{ama, kofi, esi} {
		deposit(cur, m, id)
	}
	uassert.Equal(t, 1, PayoutsMade(id))
}

func TestPublicCirclesStayOpenToAll(cur realm, t *testing.T) {
	reset()
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	id := CreateCircle(cross(cur), "Everyone", 3, contribution, testRoundMinutes, false)
	uassert.False(t, IsInviteOnly(id))
	testing.SetRealm(testing.NewUserRealm(yaw))
	Join(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(ama))
	uassert.AbortsWithMessage(t, cur, susu.ErrNotInviteOnly.Error(), func() { Invite(cross(cur), id, kofi) })
}

func TestUninvite(cur realm, t *testing.T) {
	reset()
	id := privateCircle(cur, t)
	invite(cur, ama, id, kofi)
	invite(cur, ama, id, esi)
	invite(cur, ama, id, yaw)

	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	Uninvite(cross(cur), id, esi)
	assertMembers(t, Invited(id), kofi, yaw)

	testing.SetRealm(testing.NewUserRealm(esi))
	uassert.AbortsWithMessage(t, cur, susu.ErrNotInvited.Error(), func() { Join(cross(cur), id) })

	// Someone who has already taken a seat keeps it.
	testing.SetRealm(testing.NewUserRealm(kofi))
	Join(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(ama))
	uassert.AbortsWithMessage(t, cur, ErrAlreadyMember.Error(), func() { Uninvite(cross(cur), id, kofi) })
	uassert.AbortsWithMessage(t, cur, susu.ErrNotOnList.Error(), func() { Uninvite(cross(cur), id, esi) })
	assertMembers(t, Members(id), ama, kofi)

	// A member who leaves is still invited and may come back.
	testing.SetRealm(testing.NewUserRealm(kofi))
	Leave(cross(cur), id)
	Join(cross(cur), id)
	assertMembers(t, Members(id), ama, kofi)
}

type inviteCase struct {
	name string
	by   address
	addr address
	want string
}

func TestInviteRejections(cur realm, t *testing.T) {
	tests := []inviteCase{
		{"not the organiser", kofi, esi, ErrNotOrganiser.Error()},
		{"already invited", ama, kofi, susu.ErrAlreadyInvited.Error()},
		{"already a member", ama, ama, ErrAlreadyMember.Error()},
		{"not an address", ama, address("g1notreal"), susu.ErrBadAddress.Error()},
		{"empty address", ama, address(""), susu.ErrBadAddress.Error()},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) { runInviteCase(cur, t, tc) })
	}
}

func runInviteCase(cur realm, t *testing.T, tc inviteCase) {
	reset()
	id := privateCircle(cur, t)
	invite(cur, ama, id, kofi)
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(tc.by))
	uassert.AbortsWithMessage(t, cur, tc.want, func() { Invite(cross(cur), id, tc.addr) })
	assertMembers(t, Invited(id), kofi)
}

func TestInviteListIsBounded(cur realm, t *testing.T) {
	reset()
	id := privateCircle(cur, t)
	for i := 0; i < susu.MaxInvites; i++ {
		invite(cur, ama, id, testAddr(i))
	}
	uassert.Equal(t, susu.MaxInvites, len(Invited(id)))
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	uassert.AbortsWithMessage(t, cur, susu.ErrTooManyInvites.Error(), func() { Invite(cross(cur), id, yaw) })

	// Coins are never accepted with an invite.
	withCoins(ugnot(1))
	testing.SetRealm(testing.NewUserRealm(ama))
	uassert.AbortsWithMessage(t, cur, susu.ErrUnexpectedSend.Error(), func() { Uninvite(cross(cur), id, testAddr(0)) })
}

func TestInvitedReturnsACopy(cur realm, t *testing.T) {
	reset()
	id := privateCircle(cur, t)
	invite(cur, ama, id, kofi)
	got := Invited(id)
	got[0] = yaw
	assertMembers(t, Invited(id), kofi)
}

func TestRenderInviteOnly(cur realm, t *testing.T) {
	reset()
	id := privateCircle(cur, t)
	invite(cur, ama, id, kofi)
	invite(cur, ama, id, esi)
	testing.SetRealm(testing.NewUserRealm(kofi))
	Join(cross(cur), id)
	_ = id

	home := Render("")
	uassert.True(t, strings.Contains(home, "🔒 invite only"), home)
	uassert.False(t, strings.Contains(home, "Take a seat]("+webPath+"$help&func=Join&id=1)"), "no public join link for a private circle")

	page := Render("c/1")
	for _, w := range []string{
		"· 🔒 invite only",
		"### 🔒 Invite list",
		"Take a seat (invited only)",
		"$help&func=Invite&id=1&addr=",
		"✅ seat 2",
		"not joined yet",
	} {
		if !strings.Contains(page, w) {
			t.Errorf("invite-only page is missing %q\n---\n%s", w, page)
		}
	}
}
