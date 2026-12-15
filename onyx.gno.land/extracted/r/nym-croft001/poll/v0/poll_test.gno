package poll

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-croft001/croftkit/v0"
)

func resetPolls() {
	polls = avl.Tree{}
	totalVotes = 0
	uniqueVoters = avl.Tree{}
}

func assertAborts(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Errorf("%s: expected abort/panic, got none", label)
	}
}

// TestPollVoteStuffingAndDeadlineT14 covers E3 security threat T14:
// 1 address = 1 vote, voting rejected after Close() or block deadline,
// and realm callers rejected (T2).
func TestPollVoteStuffingAndDeadlineT14(cur realm, t *testing.T) {
	resetPolls()
	owner := testutils.TestAddress("poll-owner")
	alice := testutils.TestAddress("poll-alice")
	bob := testutils.TestAddress("poll-bob")
	testing.SetHeight(1000)

	// Realm caller cannot create a poll (T2).
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/v0"))
	assertAborts(t, "realm Create", func() {
		Create(cross(cur), "hub", "Q?", "Yes ; No", 0)
	})

	// Owner creates poll with 100-block deadline.
	testing.SetRealm(testing.NewUserRealm(owner))
	Create(cross(cur), "hub", "Next meetup topic?", "Interrealm v2 ; gnoweb UI ; gnomcp Agents", 100)

	// Alice votes once; second vote panics (T14 vote stuffing).
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), owner, "hub", 0)
	assertAborts(t, "T14 double vote", func() {
		Vote(cross(cur), owner, "hub", 1)
	})

	// Out-of-range option panics.
	testing.SetRealm(testing.NewUserRealm(bob))
	assertAborts(t, "invalid option index", func() {
		Vote(cross(cur), owner, "hub", 5)
	})

	// Bob votes on option 2.
	Vote(cross(cur), owner, "hub", 2)
	if VoteCount(owner, "hub") != 2 {
		t.Fatalf("expected 2 votes, got %d", VoteCount(owner, "hub"))
	}

	// Render shows percentages and vote buttons while open.
	out := Widget().Render(croftkit.RenderCtx{Owner: owner, PageID: "hub"})
	for _, want := range []string{"Next meetup topic?", "50% (1)", "Vote:", "Total votes: 2"} {
		if !strings.Contains(out, want) {
			t.Errorf("poll render missing %q:\n%s", want, out)
		}
	}

	// Advance past deadline -> voting must abort (T14).
	testing.SkipHeights(100)
	carol := testutils.TestAddress("poll-carol")
	testing.SetRealm(testing.NewUserRealm(carol))
	assertAborts(t, "T14 vote after deadline", func() {
		Vote(cross(cur), owner, "hub", 0)
	})

	// Closed poll renders _(closed)_ and omits Vote buttons.
	closedOut := Widget().Render(croftkit.RenderCtx{Owner: owner, PageID: "hub"})
	if !strings.Contains(closedOut, "_(closed)_") || strings.Contains(closedOut, "Vote:") {
		t.Errorf("closed poll should hide vote buttons:\n%s", closedOut)
	}
}

func TestPollCloseAndForgerySanitized(cur realm, t *testing.T) {
	resetPolls()
	owner := testutils.TestAddress("poll-close-owner")
	visitor := testutils.TestAddress("poll-close-visitor")

	testing.SetRealm(testing.NewUserRealm(owner))
	Create(cross(cur), "p1", `Pick <gno-button href="/r/x$help" />`, `OptA ; OptB`, 0)

	out := Widget().Render(croftkit.RenderCtx{Owner: owner, PageID: "p1"})
	if strings.Contains(out, "/r/x$help") {
		t.Fatalf("forged $help in poll question survived:\n%s", out)
	}

	// Owner closes manually; subsequent vote rejected.
	Close(cross(cur), "p1")
	testing.SetRealm(testing.NewUserRealm(visitor))
	assertAborts(t, "vote after Close", func() {
		Vote(cross(cur), owner, "p1", 0)
	})
}
