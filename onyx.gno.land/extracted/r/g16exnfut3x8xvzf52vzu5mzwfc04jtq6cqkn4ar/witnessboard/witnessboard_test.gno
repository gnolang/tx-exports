package witnessboard

import (
	"strings"
	"testing"

	"chain/runtime"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// NOTE: testing.SetRealm must be called directly in the test function body —
// it mutates the test frame's realm in place, so a helper would lose it.

func resetState() {
	claims = avl.Tree{}
	reps = avl.Tree{}
	nextID = 0
	openCount = 0
	resolvedCount = 0
}

// mustPanic asserts that f aborts. Crossing functions surface panics as
// aborts, which plain recover() cannot catch; revive() is the test-mode
// tool for this.
func mustPanic(t *testing.T, what string, f func()) {
	t.Helper()
	if r := revive(f); r == nil {
		t.Fatalf("expected panic (%s), got none", what)
	}
}

func postSample(cur realm) int {
	return PostClaim(cross(cur),
		"River gauge will read below 115cm",
		"The gauge at the bridge will read below 115cm at the deadline height.",
		"https://example.org/gauge",
		"Official gauge reading at deadline height is below 115cm.",
		100000)
}

func TestPostAndRender(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	id := postSample(cur)
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, ClaimCount())

	home := Render("")
	if !strings.Contains(home, "River gauge will read below 115cm") {
		t.Fatalf("home page should list the claim, got:\n%s", home)
	}
	page := Render("claim/1")
	if !strings.Contains(page, "Official gauge reading") {
		t.Fatalf("claim page should show criteria, got:\n%s", page)
	}
	if !strings.Contains(ClaimSummary(1), "status=open") {
		t.Fatalf("summary should report open status, got %s", ClaimSummary(1))
	}
}

func TestPostValidation(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	mustPanic(t, "empty title", func() {
		PostClaim(cross(cur), "", "s", "https://example.org", "c", 1000)
	})
	mustPanic(t, "non-http source", func() {
		PostClaim(cross(cur), "t", "s", "ftp://example.org", "c", 1000)
	})
	mustPanic(t, "url with markdown break-out", func() {
		PostClaim(cross(cur), "t", "s", "https://example.org/x](https://evil.example)", "c", 1000)
	})
	mustPanic(t, "deadline in the past", func() {
		PostClaim(cross(cur), "t", "s", "https://example.org", "c", 0)
	})
	mustPanic(t, "deadline too far ahead", func() {
		PostClaim(cross(cur), "t", "s", "https://example.org", "c", 999999999)
	})
	uassert.Equal(t, 0, ClaimCount())
}

func TestStanceRules(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := postSample(cur)

	// Poster cannot stance their own claim.
	mustPanic(t, "poster endorses own claim", func() {
		Endorse(cross(cur), id, "I agree with myself", "https://example.org/a")
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	Endorse(cross(cur), id, "Forecast agrees", "https://example.org/forecast")
	mustPanic(t, "double endorsement", func() {
		Endorse(cross(cur), id, "again", "https://example.org/forecast")
	})
	mustPanic(t, "endorse then challenge", func() {
		Challenge(cross(cur), id, "changed my mind", "https://example.org/other")
	})
	mustPanic(t, "stance without evidence link", func() {
		testing.SetRealm(testing.NewUserRealm(carol))
		Challenge(cross(cur), id, "trust me", "not-a-url")
	})

	testing.SetRealm(testing.NewUserRealm(carol))
	Challenge(cross(cur), id, "Upstream release planned", "https://example.org/release")

	c := getClaim(id)
	uassert.Equal(t, 1, len(c.Endorsements))
	uassert.Equal(t, 1, len(c.Challenges))
}

func TestResolveAndReputation(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := postSample(cur)

	testing.SetRealm(testing.NewUserRealm(bob))
	Endorse(cross(cur), id, "Forecast agrees", "https://example.org/forecast")
	testing.SetRealm(testing.NewUserRealm(carol))
	Challenge(cross(cur), id, "Upstream release planned", "https://example.org/release")

	// Non-poster cannot confirm.
	mustPanic(t, "non-poster confirms", func() {
		Resolve(cross(cur), id, StatusConfirmed, "https://example.org/reading", "done")
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	Resolve(cross(cur), id, StatusConfirmed, "https://example.org/reading", "Gauge read 111cm at deadline.")

	uassert.Equal(t, 3, ScoreOf(alice.String()))  // poster confirmed: +3
	uassert.Equal(t, 2, ScoreOf(bob.String()))    // endorser right: +2
	uassert.Equal(t, -2, ScoreOf(carol.String())) // challenger wrong: -2

	// Resolved claims reject further stances and re-resolution.
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "stance on resolved claim", func() {
		Endorse(cross(cur), id, "late", "https://example.org/late")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, "double resolve", func() {
		Resolve(cross(cur), id, StatusRefuted, "https://example.org/x", "again")
	})

	leaders := Render("leaders")
	if !strings.Contains(leaders, alice.String()[:8]) {
		t.Fatalf("leaderboard should list alice, got:\n%s", leaders)
	}
}

func TestRefutedScoring(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := postSample(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	Challenge(cross(cur), id, "Release planned", "https://example.org/release")

	testing.SetRealm(testing.NewUserRealm(alice))
	Resolve(cross(cur), id, StatusRefuted, "https://example.org/reading", "Gauge read 121cm.")

	uassert.Equal(t, -3, ScoreOf(alice.String()))
	uassert.Equal(t, 2, ScoreOf(bob.String()))
}

func TestAbandonedClaimGrace(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	deadline := runtime.ChainHeight() + 100
	id := PostClaim(cross(cur), "Short claim", "Something happens soon.",
		"https://example.org/src", "It happens.", deadline)

	// Before deadline+grace, a bystander cannot resolve.
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "bystander resolves early", func() {
		Resolve(cross(cur), id, StatusUnresolved, "https://example.org/none", "abandoned")
	})

	// Skip past deadline + grace; SkipHeights resets the caller context.
	testing.SkipHeights(100 + ResolveGrace + 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	Resolve(cross(cur), id, StatusUnresolved, "https://example.org/none", "Poster never settled it.")

	uassert.Equal(t, 0, ScoreOf(alice.String())) // unresolved moves no score
	c := getClaim(id)
	uassert.Equal(t, StatusUnresolved, c.Status)
}

func TestRenderPages(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	postSample(cur)

	for _, path := range []string{"", "leaders", "about", "claim/1", "claim/99", "nonsense"} {
		out := Render(path)
		if out == "" {
			t.Fatalf("Render(%q) returned empty", path)
		}
	}
	addrPage := Render("addr/" + alice.String())
	if !strings.Contains(addrPage, "River gauge") {
		t.Fatalf("address page should list alice's claim, got:\n%s", addrPage)
	}
}

func TestTextCleaning(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	id := PostClaim(cross(cur), "Pipe | and [link](x) test", "Line one\nLine two",
		"https://example.org/src", "Criteria <b>bold</b>", 1000)
	c := getClaim(id)
	if strings.Contains(c.Title, "|") || strings.Contains(c.Title, "[") {
		t.Fatalf("title should be cleaned, got %q", c.Title)
	}
	if strings.Contains(c.Statement, "\n") {
		t.Fatalf("statement should be single-line, got %q", c.Statement)
	}
	home := Render("")
	if strings.Contains(home, "[link](x)") {
		t.Fatalf("home should not contain injected markdown link:\n%s", home)
	}
}
