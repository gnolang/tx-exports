package tavernledger

import (
	"chain"
	"chain/banker"
	"fmt"
	"strings"
	"testing"
)

// Valid bech32 test addresses (from the official docs examples).
// realmAddr is this package's on-chain address. Tips in tests are
// issued here, mirroring how a real -send lands at the realm. (cur in
// a test mutates with SetRealm, so cur.Address() is not stable there.)
// If you replace the g166s6xn3h8ztuqslx4l69ayt5eqn4vfeuk3dv9a placeholder for deployment, this
// path changes with it.
var realmAddr = chain.PackageAddress("gno.land/r/g166s6xn3h8ztuqslx4l69ayt5eqn4vfeuk3dv9a/tavernledger")

var (
	alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob   = address("g17m4ga9t9dxn8uf06p3cahdavzfexe33ecg8v2s")
	carol = address("g1rsk9cwv034cw3s6csjeun2jqypj0ztpecqcm3v")
	dave  = address("g1dvqd8qgvavqayxklzfdmccd2eps263p43pu2c6")
)

// NOTE: testing.SetRealm must run in the same frame as the cross call
// it prepares, so the SetRealm/SetOriginCaller/SetOriginSend triple is
// inlined before every call below instead of hidden in a helper.

func resetState() {
	profiles = make(map[address]*Profile)
	profileOrder = nil
	endorsements = nil
	tips = nil
	seenEndorsement = make(map[string]bool)
	seenPeer = make(map[string]bool)
	totalTips = 0
	totalClaimed = 0
}

// mustAbort asserts fn panics (aborts) with a message containing substr.
// A panic inside a crossing call cannot be caught with recover() from
// another realm frame; revive() is the Gno mechanism for it (the same
// one gno.land/p/nt/uassert/v0 uses), inlined here so the tests stay
// self-contained with no external package dependency.
func mustAbort(t *testing.T, substr string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected abort containing %q, got none", substr)
	}
	if got := fmt.Sprintf("%v", r); !strings.Contains(got, substr) {
		t.Fatalf("abort message %q does not contain %q", got, substr)
	}
}

func TestRegisterProfile(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	msg := RegisterProfile(cross(cur), "  Alice | [the] *great*  ", "Go, go, REVIEW, docs", "Line one\nLine two")
	if !strings.Contains(msg, "Alice") {
		t.Fatalf("unexpected welcome message: %q", msg)
	}
	name, skills, endorsements, peers, received, pending, score, exists := GetProfile(alice)
	if !exists || endorsements != 0 || peers != 0 || received != 0 || pending != 0 || score != 0 {
		t.Fatalf("fresh profile should be zeroed, got exists=%v e=%d peers=%d recv=%d pend=%d score=%d",
			exists, endorsements, peers, received, pending, score)
	}
	if strings.ContainsAny(name, "|[]*") {
		t.Fatalf("name not sanitized: %q", name)
	}
	if skills != "go, review, docs" {
		t.Fatalf("skills not normalized/deduped: %q", skills)
	}
	if ProfileCount() != 1 {
		t.Fatalf("expected 1 profile, got %d", ProfileCount())
	}

	// Duplicate registration panics; UpdateProfile is the way.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	mustAbort(t, "profile already exists", func() {
		RegisterProfile(cross(cur), "Alice Again", "", "")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	UpdateProfile(cross(cur), "Alice B.", "go", "New bio")
	if name, _, _, _, _, _, _, _ := GetProfile(alice); name != "Alice B." {
		t.Fatalf("update did not stick: %q", name)
	}

	// Empty name panics; unregistered profile reports exists=false.
	testing.SetRealm(testing.NewUserRealm(dave))
	testing.SetOriginCaller(dave)
	testing.SetOriginSend(nil)
	mustAbort(t, "name must not be empty", func() {
		RegisterProfile(cross(cur), "   ", "", "")
	})
	if _, _, _, _, _, _, _, exists := GetProfile(dave); exists {
		t.Fatal("dave should not have a profile")
	}
}

func TestEndorsementRules(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	RegisterProfile(cross(cur), "Alice", "go, review", "Maintains the parser")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	RegisterProfile(cross(cur), "Bob", "docs, mentoring", "Writes the guides")
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	RegisterProfile(cross(cur), "Carol", "design, community", "Runs the meetup")

	// Self-endorsement is rejected.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	mustAbort(t, "cannot endorse yourself", func() {
		Endorse(cross(cur), alice, "code", "I am great")
	})
	// Unregistered recipient is rejected.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	mustAbort(t, "recipient has no profile", func() {
		Endorse(cross(cur), dave, "code", "nice work")
	})
	// Unregistered endorser is rejected.
	testing.SetRealm(testing.NewUserRealm(dave))
	testing.SetOriginCaller(dave)
	testing.SetOriginSend(nil)
	mustAbort(t, "register your own profile", func() {
		Endorse(cross(cur), alice, "code", "nice work")
	})
	// Unknown category and empty note are rejected.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	mustAbort(t, "unknown category", func() {
		Endorse(cross(cur), bob, "wizardry", "nice work")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	mustAbort(t, "needs a short note", func() {
		Endorse(cross(cur), bob, "docs", "   ")
	})

	// A valid endorsement lands and updates counters.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Endorse(cross(cur), bob, "docs", "Rewrote the onboarding guide")
	_, _, e, peers, _, _, _, _ := GetProfile(bob)
	if e != 1 || peers != 1 {
		t.Fatalf("bob should have 1 endorsement from 1 peer, got e=%d peers=%d", e, peers)
	}

	// Same triple again is rejected; a different category is fine and
	// does not double-count the distinct peer.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	mustAbort(t, "already endorsed", func() {
		Endorse(cross(cur), bob, "docs", "again")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Endorse(cross(cur), bob, "mentoring", "Paired with every new contributor")
	_, _, e, peers, _, _, _, _ = GetProfile(bob)
	if e != 2 || peers != 1 {
		t.Fatalf("bob should have 2 endorsements from 1 peer, got e=%d peers=%d", e, peers)
	}

	// A second peer raises the distinct-peer count.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	Endorse(cross(cur), bob, "docs", "Guides finally make sense")
	_, _, e, peers, _, _, score, _ := GetProfile(bob)
	if e != 3 || peers != 2 {
		t.Fatalf("bob should have 3 endorsements from 2 peers, got e=%d peers=%d", e, peers)
	}
	if score != 3*10+2*5 {
		t.Fatalf("score should be 40, got %d", score)
	}
	if BadgeOf(profiles[bob]) != "Known Helper" {
		t.Fatalf("unexpected badge: %s", BadgeOf(profiles[bob]))
	}
}

func TestTippingAndClaimAccounting(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	RegisterProfile(cross(cur), "Alice", "go, review", "Maintains the parser")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	RegisterProfile(cross(cur), "Bob", "docs, mentoring", "Writes the guides")
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	RegisterProfile(cross(cur), "Carol", "design, community", "Runs the meetup")
	bank := banker.NewReadonlyBanker()
	bobBefore := bank.GetCoin(bob, Denom)

	// Endorsement with a 0.25 GNOT tip attached.
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(Denom, 250000)))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 250000)))
	Endorse(cross(cur), bob, "review", "Caught the race in my PR")
	if PendingOf(bob) != 250000 {
		t.Fatalf("pending should be 250000, got %d", PendingOf(bob))
	}

	// Standalone tip of 0.1 GNOT.
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(Denom, 100000)))
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 100000)))
	Tip(cross(cur), bob, "thanks for the help")
	if PendingOf(bob) != 350000 {
		t.Fatalf("pending should be 350000, got %d", PendingOf(bob))
	}

	// Ledger invariant: tipped == claimed + pending.
	_, _, _, tipped, claimed, pending := Stats()
	if tipped != 350000 || claimed != 0 || pending != 350000 || tipped != claimed+pending {
		t.Fatalf("bad stats: tipped=%d claimed=%d pending=%d", tipped, claimed, pending)
	}

	// Tip without attached coins, self-tip and over-cap tip all panic.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	mustAbort(t, "attach a tip amount", func() {
		Tip(cross(cur), bob, "free money?")
	})
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(Denom, 1000)))
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 1000)))
	mustAbort(t, "cannot tip yourself", func() {
		Tip(cross(cur), bob, "to me")
	})
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(Denom, MaxTipUgnot+1)))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, MaxTipUgnot+1)))
	mustAbort(t, "exceeds the per-tip cap", func() {
		Tip(cross(cur), bob, "too much")
	})
	// Coins attached to a non-payment function panic instead of sticking.
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(Denom, 1000)))
	testing.SetRealm(testing.NewUserRealm(dave))
	testing.SetOriginCaller(dave)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 1000)))
	mustAbort(t, "takes no payment", func() {
		RegisterProfile(cross(cur), "Dave", "", "")
	})

	// Claim moves exactly the pending amount to bob.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	msg := ClaimTips(cross(cur))
	if !strings.Contains(msg, "350000") {
		t.Fatalf("unexpected claim message: %q", msg)
	}
	if got := bank.GetCoin(bob, Denom) - bobBefore; got != 350000 {
		t.Fatalf("bob balance should grow by 350000, grew by %d", got)
	}
	if PendingOf(bob) != 0 {
		t.Fatalf("pending should be 0 after claim, got %d", PendingOf(bob))
	}
	_, _, _, tipped, claimed, pending = Stats()
	if tipped != claimed+pending || claimed != 350000 {
		t.Fatalf("invariant broken after claim: tipped=%d claimed=%d pending=%d", tipped, claimed, pending)
	}

	// Second claim with nothing pending panics.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	mustAbort(t, "no pending tips", func() {
		ClaimTips(cross(cur))
	})
}

func TestLeaderboardOrdering(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	RegisterProfile(cross(cur), "Alice", "go, review", "Maintains the parser")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	RegisterProfile(cross(cur), "Bob", "docs, mentoring", "Writes the guides")
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	RegisterProfile(cross(cur), "Carol", "design, community", "Runs the meetup")
	testing.SetRealm(testing.NewUserRealm(dave))
	testing.SetOriginCaller(dave)
	testing.SetOriginSend(nil)
	RegisterProfile(cross(cur), "Dave", "ops", "")

	// Bob: 2 endorsements from 2 peers -> 30 points.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Endorse(cross(cur), bob, "docs", "great guides")
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	Endorse(cross(cur), bob, "community", "great meetup talk")
	// Alice: 1 endorsement + a huge tip. Tip bonus caps at 50, so
	// 10 + 5 + 50 = 65: ahead of bob, but only just, despite 10 GNOT.
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(Denom, MaxTipUgnot)))
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, MaxTipUgnot)))
	Endorse(cross(cur), alice, "code", "shipped the parser")
	// Carol: 1 endorsement, no tip -> 15. Dave: nothing -> 0.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Endorse(cross(cur), carol, "design", "new landing page")

	board := Leaderboard(0)
	want := []address{alice, bob, carol, dave}
	if len(board) != len(want) {
		t.Fatalf("leaderboard length %d, want %d", len(board), len(want))
	}
	for i := range want {
		if board[i] != want[i] {
			t.Fatalf("rank %d: got %s want %s", i+1, board[i], want[i])
		}
	}
	if top := Leaderboard(2); len(top) != 2 || top[0] != alice {
		t.Fatalf("Leaderboard(2) wrong: %v", top)
	}
	// The cap is real: alice's tip bonus is 50, not 100.
	if _, _, _, _, _, _, score, _ := GetProfile(alice); score != 65 {
		t.Fatalf("alice score should be capped at 65, got %d", score)
	}
}

func TestRenderPages(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	RegisterProfile(cross(cur), "Alice", "go, review", "Maintains the parser")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	RegisterProfile(cross(cur), "Bob", "docs, mentoring", "Writes the guides")
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginCaller(carol)
	testing.SetOriginSend(nil)
	RegisterProfile(cross(cur), "Carol", "design, community", "Runs the meetup")
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin(Denom, 100000)))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 100000)))
	Endorse(cross(cur), bob, "docs", "Rewrote the onboarding guide")

	home := Render("")
	for _, want := range []string{"# TavernLedger", "Top contributors", "Recent endorsements", "How it works", "Bob"} {
		if !strings.Contains(home, want) {
			t.Fatalf("home page missing %q", want)
		}
	}
	board := Render("leaderboard")
	for _, want := range []string{"leaderboard", "Score", "Bob", "Alice"} {
		if !strings.Contains(board, want) {
			t.Fatalf("leaderboard page missing %q", want)
		}
	}
	profile := Render("profile/" + bob.String())
	for _, want := range []string{"# Bob", "Endorsements by category", "What peers said", "onboarding guide", "0.1 GNOT"} {
		if !strings.Contains(profile, want) {
			t.Fatalf("profile page missing %q", want)
		}
	}
	cats := Render("categories")
	for _, want := range []string{"mentoring", "research"} {
		if !strings.Contains(cats, want) {
			t.Fatalf("categories page missing %q", want)
		}
	}
	guide := Render("guide")
	if !strings.Contains(guide, "gnokey maketx call") || !strings.Contains(guide, "ClaimTips") {
		t.Fatal("guide page missing commands")
	}
	if !strings.Contains(Render("nope"), "not found") {
		t.Fatal("unknown route should render a not-found page")
	}
	if !strings.Contains(Render("profile/"+dave.String()), "No profile") {
		t.Fatal("unregistered profile route should say so")
	}
}
