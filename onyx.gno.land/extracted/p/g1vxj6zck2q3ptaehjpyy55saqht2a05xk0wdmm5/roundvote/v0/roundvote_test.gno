package roundvote

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

const (
	alice address = "g1v9kxjcm9qqqqqqqqqqqqqqqqqqqqqqqqhkkcn4"
	bob   address = "g1vfhkyqqqqqqqqqqqqqqqqqqqqqqqqqqq99j5a8"
	carol address = "g1vdshymmvqqqqqqqqqqqqqqqqqqqqqqqqlxn47h"
)

func TestNewValidates(t *testing.T) {
	_, err := New(0, 0, 10)
	uassert.ErrorIs(t, err, ErrBadChoices)
	_, err = New(33, 0, 10)
	uassert.ErrorIs(t, err, ErrBadChoices)
	_, err = New(2, 10, 10)
	uassert.ErrorIs(t, err, ErrBadWindow)
	r, err := New(3, 0, 10)
	urequire.NoError(t, err)
	uassert.Equal(t, 3, r.Choices())
	uassert.Equal(t, -1, r.Winner())
}

func TestVoteRules(t *testing.T) {
	r := MustNew(3, 100, 200)
	uassert.ErrorIs(t, r.Vote(alice, 0, 99), ErrNotStarted)
	uassert.ErrorIs(t, r.Vote(alice, 3, 150), ErrBadChoice)
	uassert.ErrorIs(t, r.Vote(alice, -1, 150), ErrBadChoice)
	uassert.ErrorIs(t, r.Vote(address("nope"), 0, 150), ErrBadVoter)
	urequire.NoError(t, r.Vote(alice, 1, 150))
	uassert.ErrorIs(t, r.Vote(alice, 2, 151), ErrAlreadyVoted)
	uassert.ErrorIs(t, r.Vote(bob, 0, 200), ErrDeadline)
	uassert.Equal(t, 1, r.Total())

	c, ok := r.Ballot(alice)
	uassert.True(t, ok)
	uassert.Equal(t, 1, c)
	_, ok = r.Ballot(bob)
	uassert.False(t, ok)
}

func TestCountsIsACopy(t *testing.T) {
	r := MustNew(2, 0, 10)
	urequire.NoError(t, r.Vote(alice, 0, 1))
	c := r.Counts()
	c[0] = 99
	uassert.Equal(t, 1, r.Counts()[0])
}

func TestCloseSingleLeader(t *testing.T) {
	r := MustNew(3, 0, 10)
	urequire.NoError(t, r.Vote(alice, 2, 1))
	urequire.NoError(t, r.Vote(bob, 2, 2))
	urequire.NoError(t, r.Vote(carol, 0, 3))
	uassert.ErrorIs(t, r.Close(9, 0), ErrStillOpen)
	uassert.ErrorIs(t, r.Close(10, 1), ErrBadLeaderPick)
	urequire.NoError(t, r.Close(10, 0))
	uassert.Equal(t, 2, r.Winner())
	uassert.True(t, r.Closed())
	uassert.ErrorIs(t, r.Close(11, 0), ErrClosed)
	uassert.ErrorIs(t, r.Vote(address("g1v3shvegqqqqqqqqqqqqqqqqqqqqqqqqqhnee6f"), 0, 5), ErrClosed)
}

func TestCloseTie(t *testing.T) {
	r := MustNew(3, 0, 10)
	urequire.NoError(t, r.Vote(alice, 0, 1))
	urequire.NoError(t, r.Vote(bob, 2, 2))
	leaders := r.Leaders()
	urequire.Equal(t, 2, len(leaders))
	uassert.Equal(t, 0, leaders[0])
	uassert.Equal(t, 2, leaders[1])
	urequire.NoError(t, r.Close(10, 1))
	uassert.Equal(t, 2, r.Winner())
}

func TestCloseEmpty(t *testing.T) {
	r := MustNew(2, 0, 10)
	uassert.Equal(t, 0, len(r.Leaders()))
	urequire.NoError(t, r.Close(10, 0))
	uassert.Equal(t, -1, r.Winner())
}

func TestClockHelpers(t *testing.T) {
	r := MustNew(2, 5, 10)
	uassert.False(t, r.Open(4))
	uassert.True(t, r.Open(5))
	uassert.False(t, r.Open(10))
	uassert.False(t, r.Expired(9))
	uassert.True(t, r.Expired(10))
	urequire.NoError(t, r.Close(10, 0))
	uassert.False(t, r.Expired(11))
}

func TestBallotsInOrder(t *testing.T) {
	r := MustNew(2, 0, 10)
	urequire.NoError(t, r.Vote(carol, 1, 1))
	urequire.NoError(t, r.Vote(alice, 0, 2))
	urequire.NoError(t, r.Vote(bob, 1, 3))
	all := r.Ballots(0, 10)
	urequire.Equal(t, 3, len(all))
	uassert.Equal(t, carol.String(), all[0].Voter.String())
	uassert.Equal(t, alice.String(), all[1].Voter.String())
	uassert.Equal(t, 1, all[2].Choice)
	page := r.Ballots(1, 1)
	urequire.Equal(t, 1, len(page))
	uassert.Equal(t, alice.String(), page[0].Voter.String())
	uassert.Equal(t, 0, len(r.Ballots(-1, 5)))
}

func TestDigestCommitsToBallots(t *testing.T) {
	a := MustNew(2, 0, 10)
	b := MustNew(2, 0, 10)
	empty := a.Digest()
	urequire.NoError(t, a.Vote(alice, 0, 1))
	urequire.NoError(t, b.Vote(alice, 1, 1))
	uassert.NotEqual(t, empty, a.Digest())
	uassert.NotEqual(t, a.Digest(), b.Digest())
	uassert.Equal(t, 64, len(a.Digest()))
}
