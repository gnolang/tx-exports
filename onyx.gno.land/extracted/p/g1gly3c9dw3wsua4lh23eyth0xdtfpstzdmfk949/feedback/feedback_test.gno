package feedback

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	a  = testutils.TestAddress("a")
	b  = testutils.TestAddress("b")
	c  = testutils.TestAddress("c")
	t0 = time.Date(2026, 12, 16, 20, 0, 0, 0, time.UTC)
)

func TestRatings(t *testing.T) {
	var r Ratings
	uassert.ErrorIs(t, r.Rate("s1", a, 6), ErrStars)
	uassert.NoError(t, r.Rate("s1", a, 5))
	uassert.NoError(t, r.Rate("s1", b, 4))
	uassert.NoError(t, r.Rate("s1", c, 4))
	avg, n := r.Average("s1")
	uassert.Equal(t, 43, avg)
	uassert.Equal(t, 3, n)
	// rating again replaces, it does not add a voice
	uassert.NoError(t, r.Rate("s1", a, 1))
	avg, n = r.Average("s1")
	uassert.Equal(t, 30, avg)
	uassert.Equal(t, 3, n)
	uassert.Equal(t, 1, r.Rating("s1", a))
	uassert.Equal(t, "3.0 ★ (3)", r.Stars("s1"))
	uassert.Equal(t, "no ratings yet", r.Stars("s2"))
}

func TestPolls(t *testing.T) {
	var ps Polls
	_, err := ps.Create("Only one?", []string{"yes"}, t0)
	uassert.ErrorIs(t, err, ErrQuestion)
	p, err := ps.Create("Next meetup topic?", []string{"Realms", " ", "Packages", "Gas"}, t0.Add(time.Hour))
	uassert.NoError(t, err)
	uassert.Equal(t, 3, len(p.Options)) // the blank one is dropped

	uassert.NoError(t, ps.Vote(p.ID, a, 2, t0))
	uassert.NoError(t, ps.Vote(p.ID, b, 2, t0))
	uassert.ErrorIs(t, ps.Vote(p.ID, a, 1, t0), ErrVoted)
	uassert.ErrorIs(t, ps.Vote(p.ID, c, 4, t0), ErrOption)
	uassert.ErrorIs(t, ps.Vote(p.ID, c, 1, t0.Add(time.Hour)), ErrClosed)
	uassert.ErrorIs(t, ps.Vote(7, c, 1, t0), ErrNoPoll)
	uassert.Equal(t, 2, ps.Voted(p.ID, a))

	got, _ := ps.Get(p.ID)
	uassert.Equal(t, 2, got.Counts[1])
	got.Counts[1] = 99 // a copy
	again, _ := ps.Get(p.ID)
	uassert.Equal(t, 2, again.Counts[1])

	md := again.Markdown(t0, func(o int) string { return "vote/" + string(rune('0'+o)) })
	uassert.True(t, strings.Contains(md, "| [Packages](vote/2) | 2 | ████████████████████ |"), md)
	uassert.True(t, strings.Contains(again.Markdown(t0.Add(2*time.Hour), nil), "closed"))
}
