package agenda

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	day1  = time.Date(2026, 12, 16, 9, 0, 0, 0, time.UTC)
	day2  = day1.Add(24 * time.Hour)
	alice = testutils.TestAddress("alice")
)

func TestProgrammeOrderAndTracks(t *testing.T) {
	var a Agenda
	a.AddSession("Closing", "Bo", "Main hall", "", day2.Add(8*time.Hour), 30, "")
	a.AddSession("Workshop", "Cy", "Room B", "", day1.Add(time.Hour), 90, "")
	a.AddSession("Keynote", "Ada", "Main hall", "", day1.Add(time.Hour), 45, "")
	a.AddSession("Opening", "Ada", "Main hall", "", day1, 15, "")
	var titles []string
	for _, s := range a.Sessions() {
		titles = append(titles, s.Title)
	}
	uassert.Equal(t, "Opening,Keynote,Workshop,Closing", strings.Join(titles, ","))

	md := a.Markdown(time.UTC)
	uassert.True(t, strings.Contains(md, "### Wednesday 16 December"), md)
	uassert.True(t, strings.Contains(md, "### Thursday 17 December"), md)
	uassert.True(t, strings.Contains(md, "| Time | Track | Session | Speaker |"), md)
	uassert.True(t, strings.Contains(md, "| 10:00–11:30 | Room B | **Workshop** | Cy |"), md)

	uassert.NoError(t, a.RemoveSession(2))
	uassert.ErrorIs(t, a.RemoveSession(2), ErrNoSession)
	uassert.Equal(t, 3, a.Len())
}

func TestProposals(t *testing.T) {
	var a Agenda
	p, err := a.Propose(alice, "Realms that import realms", "Alice", 20, "How Doorlist's badges are read.", day1)
	uassert.NoError(t, err)
	q, _ := a.Propose(alice, "Something else", "Alice", 20, "", day1)

	s, err := a.Accept(p.ID, "Room B", day1.Add(2*time.Hour))
	uassert.NoError(t, err)
	uassert.Equal(t, p.ID, s.Proposal)
	uassert.Equal(t, alice, s.SpeakerAddr)
	_, err = a.Accept(p.ID, "", day1)
	uassert.ErrorIs(t, err, ErrDecided)

	uassert.NoError(t, a.Reject(q.ID, "Out of scope"))
	uassert.ErrorIs(t, a.Reject(q.ID, ""), ErrDecided)
	uassert.ErrorIs(t, a.Reject(9, ""), ErrNoProposal)

	uassert.Equal(t, 1, len(a.Proposals(Accepted)))
	uassert.Equal(t, 1, len(a.Proposals(Rejected)))
	uassert.Equal(t, 0, len(a.Proposals(Pending)))
	uassert.Equal(t, "Out of scope", a.Proposals(Rejected)[0].Note)
}

func TestLimits(t *testing.T) {
	var a Agenda
	_, err := a.AddSession("  ", "", "", "", day1, 10, "")
	uassert.ErrorIs(t, err, ErrNoTitle)
	_, err = a.AddSession("x", "", "", "", day1, 0, "")
	uassert.ErrorIs(t, err, ErrMinutes)
	_, err = a.Propose(alice, "x", "", 10, strings.Repeat("a", 601), day1)
	uassert.ErrorIs(t, err, ErrAbstract)
	s, _ := a.AddSession("A title | with a pipe", "<b>", "", "", day1, 10, "")
	uassert.False(t, strings.Contains(a.Markdown(time.UTC), "<b>"))
	uassert.True(t, strings.Contains(a.Markdown(time.UTC), "A title \\| with a pipe"))
	got, ok := a.Session(s.ID)
	uassert.True(t, ok)
	got.Title = "changed" // a copy
	again, _ := a.Session(s.ID)
	uassert.Equal(t, "A title | with a pipe", again.Title)
}
