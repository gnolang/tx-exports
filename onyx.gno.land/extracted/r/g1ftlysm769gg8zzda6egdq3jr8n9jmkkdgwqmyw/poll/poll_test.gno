package poll

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Addresses taken from the official Gno docs and examples.
var (
	owner = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	alice = address("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec")
	bob   = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
)

func reset() {
	polls = nil
}

func TestCreateAndRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreatePoll(cross(cur), "Best snack?", "Chips | Fruit |Nuts")
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, PollCount())

	uassert.True(t, strings.Contains(Render(""), "Best snack?"), "list shows the question")
	detail := Render("1")
	uassert.True(t, strings.Contains(detail, "1. Chips - 0 (0%)"), "options are trimmed and listed")
	uassert.True(t, strings.Contains(detail, "3. Nuts"), "third option")
	uassert.True(t, strings.Contains(Render("9"), "not found"), "unknown id renders a message")

	j := PollJSON(1)
	uassert.True(t, strings.Contains(j, `"options":["Chips","Fruit","Nuts"]`), "json options")
	uassert.True(t, strings.Contains(j, `"votes":[0,0,0]`), "json votes")
	uassert.True(t, strings.Contains(j, `"status":"open"`), "json status")
}

func TestCreateValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, errQuestion, func() { CreatePoll(cross(cur), "  ", "a|b") })
	uassert.AbortsWithMessage(t, cur, errQuestion, func() { CreatePoll(cross(cur), "bad\nq", "a|b") })
	uassert.AbortsWithMessage(t, cur, errQuestion, func() { CreatePoll(cross(cur), strings.Repeat("x", 141), "a|b") })
	uassert.AbortsWithMessage(t, cur, errOptions, func() { CreatePoll(cross(cur), "q", "only one") })
	uassert.AbortsWithMessage(t, cur, errOptions, func() { CreatePoll(cross(cur), "q", "a||c") })
	uassert.AbortsWithMessage(t, cur, errOptions, func() { CreatePoll(cross(cur), "q", "a|b|c|d|e|f|g") })
	uassert.AbortsWithMessage(t, cur, errOptions, func() { CreatePoll(cross(cur), "q", "a|"+strings.Repeat("x", 61)) })
	uassert.Equal(t, 0, PollCount())
}

func TestVotingRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreatePoll(cross(cur), "Yes or no?", "Yes|No")

	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), id, 1)
	uassert.AbortsWithMessage(t, cur, errVoted, func() { Vote(cross(cur), id, 2) })

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, errBadOption, func() { Vote(cross(cur), id, 0) })
	uassert.AbortsWithMessage(t, cur, errBadOption, func() { Vote(cross(cur), id, 3) })
	uassert.AbortsWithMessage(t, cur, errUnknown, func() { Vote(cross(cur), 7, 1) })
	Vote(cross(cur), id, 2)

	p := polls[0]
	uassert.Equal(t, 1, p.votes[0])
	uassert.Equal(t, 1, p.votes[1])
	uassert.Equal(t, 2, p.total)
	uassert.True(t, strings.Contains(Render("1"), "1. Yes - 1 (50%)"), "percentages")
}

func TestClose(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreatePoll(cross(cur), "Open?", "Yes|No")

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, errNotOwner, func() { ClosePoll(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(owner))
	ClosePoll(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, errNotClosed, func() { ClosePoll(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, errClosed, func() { Vote(cross(cur), id, 1) })
	uassert.True(t, strings.Contains(PollJSON(id), `"status":"closed"`), "json shows closed")
}

func TestMarkdownIsEscaped(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	CreatePoll(cross(cur), "[click](http://evil)", "a|b")
	uassert.False(t, strings.Contains(Render(""), "[click]("), "question cannot become a link")
}
