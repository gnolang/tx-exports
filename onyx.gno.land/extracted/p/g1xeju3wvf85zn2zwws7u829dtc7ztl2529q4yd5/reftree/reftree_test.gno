package reftree

import (
	"strconv"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
)

func TestJoinChain(t *testing.T) {
	tr := New(alice)
	urequire.NoError(t, tr.Join(bob, alice))
	urequire.NoError(t, tr.Join(carol, bob))

	uassert.Equal(t, 3, tr.Size())
	uassert.Equal(t, 2, tr.MaxDepth())
	uassert.Equal(t, 2, tr.Depth(carol))
	uassert.Equal(t, -1, tr.Depth(dave))

	ref, ok := tr.ReferrerOf(carol)
	uassert.True(t, ok)
	uassert.Equal(t, bob, ref)

	_, ok = tr.ReferrerOf(alice)
	uassert.False(t, ok, "root has no referrer")
	_, ok = tr.ReferrerOf(dave)
	uassert.False(t, ok, "non-member has no referrer")

	anc := tr.Ancestors(carol, 10)
	uassert.Equal(t, 2, len(anc))
	uassert.Equal(t, bob, anc[0])
	uassert.Equal(t, alice, anc[1])
	uassert.Equal(t, 1, len(tr.Ancestors(carol, 1)))
	uassert.Equal(t, 0, len(tr.Ancestors(alice, 5)))

	uassert.Equal(t, 1, tr.InviteCount(alice))
	uassert.Equal(t, 1, tr.InviteCount(bob))
	uassert.Equal(t, 0, tr.InviteCount(carol))
}

func TestJoinRefusals(t *testing.T) {
	tr := New(alice)
	uassert.ErrorIs(t, tr.Join(alice, alice), ErrSelfReferral)
	uassert.ErrorIs(t, tr.Join(bob, bob), ErrSelfReferral)
	uassert.ErrorIs(t, tr.Join(bob, carol), ErrUnknownReferrer)

	urequire.NoError(t, tr.Join(bob, alice))
	uassert.ErrorIs(t, tr.Join(bob, alice), ErrAlreadyMember, "referrer is set once")
	uassert.ErrorIs(t, tr.Join(alice, bob), ErrAlreadyMember, "root cannot rejoin under its invitee")
	uassert.ErrorIs(t, tr.Join(address("bogus"), alice), ErrInvalidAddress)

	ref, _ := tr.ReferrerOf(bob)
	uassert.Equal(t, alice, ref, "failed joins change nothing")
	uassert.Equal(t, 2, tr.Size())
}

func TestInviteesAreCopies(t *testing.T) {
	tr := New(alice)
	tr.Join(bob, alice)
	tr.Join(carol, alice)
	inv := tr.Invitees(alice)
	uassert.Equal(t, 2, len(inv))
	inv[0] = dave
	uassert.Equal(t, bob, tr.Invitees(alice)[0])
}

func TestTop(t *testing.T) {
	tr := New(alice)
	tr.Join(bob, alice)
	tr.Join(carol, bob)
	tr.Join(dave, bob)
	top := tr.Top(5)
	uassert.Equal(t, 2, len(top))
	uassert.Equal(t, bob, top[0].Address)
	uassert.Equal(t, 2, top[0].Invites)
	uassert.Equal(t, alice, top[1].Address)
	uassert.Equal(t, 1, len(tr.Top(1)))
}

func TestThousandMembers(t *testing.T) {
	tr := New(alice)
	prev := alice
	var mid address
	for i := 0; i < 999; i++ {
		a := testutils.TestAddress("m" + strconv.Itoa(i))
		// Half chain, half fan-out from the root.
		ref := prev
		if i%2 == 1 {
			ref = alice
		}
		urequire.NoError(t, tr.Join(a, ref))
		if i%2 == 0 {
			prev = a
		}
		if i == 500 {
			mid = a
		}
	}
	uassert.Equal(t, 1000, tr.Size())
	uassert.Equal(t, 500, tr.MaxDepth())
	uassert.Equal(t, 251, tr.Depth(mid))
	uassert.Equal(t, 251, len(tr.Ancestors(mid, 1000)))
	uassert.Equal(t, alice, tr.Ancestors(mid, 1000)[250])
	uassert.Equal(t, 500, tr.InviteCount(alice))
}
