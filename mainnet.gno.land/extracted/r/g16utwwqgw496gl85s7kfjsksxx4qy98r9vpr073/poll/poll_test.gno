package poll

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

func TestCreateVoteClose(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreatePoll(cross(cur), "  Best place to build?  ", "Gno | Go |Both")
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, Count())

	Vote(cross(cur), id, 1)
	uassert.True(t, HasVoted(id, alice))

	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), id, 1)
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), id, 3)

	q, opts, votes, closed, ok := Results(id)
	uassert.True(t, ok)
	uassert.False(t, closed)
	uassert.Equal(t, "Best place to build?", q)
	uassert.Equal(t, 3, len(opts))
	uassert.Equal(t, "Go", opts[1])
	uassert.Equal(t, 2, votes[0])
	uassert.Equal(t, 0, votes[1])
	uassert.Equal(t, 1, votes[2])

	out := Render("1")
	uassert.True(t, strings.Contains(out, "Best place to build?"))
	uassert.True(t, strings.Contains(out, "2 vote(s), 66%"))
	uassert.True(t, strings.Contains(out, "3 vote(s) in total."))
	uassert.True(t, strings.Contains(Render(""), "#1 Best place to build?"))

	testing.SetRealm(testing.NewUserRealm(alice))
	Close(cross(cur), id)
	_, _, _, closed, _ = Results(id)
	uassert.True(t, closed)
	uassert.True(t, strings.Contains(Render("1"), "Closed."))
}

func TestVoteTwiceAborts(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreatePoll(cross(cur), "Tabs or spaces?", "Tabs|Spaces")
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), id, 2)
	uassert.AbortsWithMessage(t, cur, "this address already voted in this poll", func() {
		Vote(cross(cur), id, 1)
	})
}

func TestOnlyCreatorCloses(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreatePoll(cross(cur), "Ship on Friday?", "Yes|No")
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "only the poll creator can close it", func() {
		Close(cross(cur), id)
	})
}

func TestClosedPollRejectsVotes(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreatePoll(cross(cur), "Coffee or tea?", "Coffee|Tea")
	Close(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "poll is closed", func() {
		Vote(cross(cur), id, 1)
	})
}

func TestInvalidInputAborts(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "question cannot be empty", func() {
		CreatePoll(cross(cur), "   ", "A|B")
	})
	uassert.AbortsWithMessage(t, cur, "a poll needs 2 to 6 options separated by |", func() {
		CreatePoll(cross(cur), "Only one?", "A")
	})
	uassert.AbortsWithMessage(t, cur, "duplicate option: a", func() {
		CreatePoll(cross(cur), "Same twice?", "A|a")
	})
	id := CreatePoll(cross(cur), "Pick one", "A|B")
	uassert.AbortsWithMessage(t, cur, "option must be between 1 and 2", func() {
		Vote(cross(cur), id, 3)
	})
	uassert.AbortsWithMessage(t, cur, "poll 99 not found", func() {
		Vote(cross(cur), 99, 1)
	})
}
