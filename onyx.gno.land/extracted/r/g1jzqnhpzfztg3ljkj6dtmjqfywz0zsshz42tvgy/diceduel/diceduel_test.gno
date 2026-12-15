package diceduel

import (
	"crypto/bech32"
	"strings"
	"testing"
	"time"

	"chain"
	"chain/banker"
)

// Test helpers: the gno.land/p/nt testutils/uassert packages cannot be
// fetched on this machine (chain RPC unreachable), so the helpers below
// are implemented locally with stdlib only.
//
// CALLER RULE (learned the hard way, 2026-12-11): testing.SetRealm
// attaches its override to the frame that calls it, and the override
// dies when that frame returns. So the caller MUST be set directly in
// the frame that makes the cross call — either inline in the test
// function body, or inside a helper that also makes the call in the
// same frame. Never set the caller in a helper that returns before
// the call, and never set it inside assertAborts: sequential
// SetRealm calls from successive helper frames leave stale overrides
// that the identity walk finds first (verified: 2nd call still saw
// the 1st caller). The pattern below follows heirrealm's tests.
//
// BALANCE RULE (test machine only): unsafe.OriginSend() is virtual —
// it declares the send envelope but moves no coins. Only
// testing.IssueCoins funds the realm and banker.SendCoins moves
// coins. So fundRealm() pre-funds the realm with what payouts need,
// and realm-balance assertions count issued-minus-paid-out.

const testPkgPath = "gno.land/r/g1jzqnhpzfztg3ljkj6dtmjqfywz0zsshz42tvgy/diceduel"

// testAddress derives a deterministic test address from a short name
// (same construction as gno.land/p/nt/testutils/v0.TestAddress).
func testAddress(name string) address {
	if len(name) > 20 {
		panic("address name cannot be greater than 20 bytes")
	}
	addr := []byte("____________________")
	copy(addr[:], name)
	converted, err := bech32.ConvertBits(addr, 8, 5, true)
	if err != nil {
		panic(err)
	}
	enc, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

// fundRealm tops up the realm address so payouts can succeed.
func fundRealm(amount int64) {
	pkgAddr := chain.PackageAddress(testPkgPath)
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: DenomUGNOT, Amount: amount}})
}

// realmBalance reads the realm's ugnot balance.
func realmBalance() int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoin(chain.PackageAddress(testPkgPath), DenomUGNOT)
}

// balanceOf reads any address's ugnot balance.
func balanceOf(a address) int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoin(a, DenomUGNOT)
}

// assertAborts checks that f(cross(rlm)) aborts with a message
// containing substr. Aborts (panics across a cross boundary) are
// caught with revive(), the same mechanism uassert uses. The caller
// must already be set by the test function frame (see CALLER RULE);
// this helper sets nothing itself.
func assertAborts(t *testing.T, rlm realm, substr string, f func(realm)) {
	t.Helper()
	r := revive(func() { f(cross(rlm)) })
	if r == nil {
		t.Fatalf("expected abort containing %q, got none", substr)
	}
	msg, ok := r.(string)
	if !ok {
		t.Fatalf("abort value is not a string: %v", r)
	}
	if !strings.Contains(msg, substr) {
		t.Fatalf("abort message %q does not contain %q", msg, substr)
	}
}

func resetTestState() {
	duels = make(map[int]*Duel)
	duelOrder = make([]int, 0)
	nextDuelID = 0
	wins = make(map[address]int)
	played = make(map[address]int)
	totalWagered = 0
	totalSettled = 0
}

func commitFor(secret string) string { return hashSecret(secret) }

// makeDuel creates a 1 GNOT duel for creator and returns its id.
// Sets the caller and makes the call in this frame (CALLER RULE).
func makeDuel(cur realm, t *testing.T, creator address, secret string) int {
	t.Helper()
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1000000}})
	return CreateDuel(cross(cur), commitFor(secret))
}

// joinDuel joins duel id for opponent with the same 1 GNOT stake.
func joinDuel(cur realm, opponent address, id int, secret string) {
	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1000000}})
	JoinDuel(cross(cur), id, commitFor(secret))
}

// revealAs reveals `secret` for duel id as `user`.
func revealAs(cur realm, user address, id int, secret string) string {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	return Reveal(cross(cur), id, secret)
}

// cancelAs cancels duel id as `user`, returning the refund.
func cancelAs(cur realm, user address, id int) int64 {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	return CancelDuel(cross(cur), id)
}

// claimForfeitAs claims the forfeit pot of duel id as `user`.
func claimForfeitAs(cur realm, user address, id int) int64 {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	return ClaimForfeit(cross(cur), id)
}

// refundExpiredAs refunds an expired duel as `user`.
func refundExpiredAs(cur realm, user address, id int) {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{})
	RefundExpired(cross(cur), id)
}

// itoa converts a small int to decimal without importing strconv.
func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	digits := ""
	for n > 0 {
		digits = string(rune('0'+n%10)) + digits
		n /= 10
	}
	return digits
}

func TestHashAndDice(t *testing.T) {
	h1 := hashSecret("my-secret")
	h2 := hashSecret("my-secret")
	if h1 != h2 {
		t.Fatalf("hash not deterministic")
	}
	if len(h1) != 64 {
		t.Fatalf("hash len %d, want 64", len(h1))
	}
	if hashSecret("other") == h1 {
		t.Fatalf("different secrets must hash differently")
	}
	for i := 0; i < 20; i++ {
		d1, d2 := dice("s1", "s2")
		if d1 < 1 || d1 > 6 || d2 < 1 || d2 > 6 {
			t.Fatalf("dice out of range: %d %d", d1, d2)
		}
	}
	if !validCommit(h1) {
		t.Fatalf("valid sha256 hex rejected")
	}
	if validCommit("xyz") || validCommit(h1[:63]) || validCommit(strings.ToUpper(h1)) {
		t.Fatalf("invalid commit accepted")
	}
}

func TestCreateDuel(cur realm, t *testing.T) {
	defer resetTestState()
	creator := testAddress("alice")
	fundRealm(10000000)
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1000000}})
	id := CreateDuel(cross(cur), commitFor("alice-secret"))
	if id != 1 {
		t.Fatalf("id %d, want 1", id)
	}
	if DuelCount() != 1 {
		t.Fatalf("DuelCount %d, want 1", DuelCount())
	}
	d := duels[id]
	if d.Status != StatusOpen {
		t.Fatalf("status %v, want OPEN", d.Status)
	}
	if d.Stake != 1000000 {
		t.Fatalf("stake %d, want 1000000", d.Stake)
	}
	if d.Creator != creator {
		t.Fatalf("creator mismatch")
	}
	// OriginSend is virtual in tests: the realm holds only the issued 10M.
	if realmBalance() != 10000000 {
		t.Fatalf("realm balance %d, want 10000000", realmBalance())
	}
}

func TestCreateDuelGuards(cur realm, t *testing.T) {
	defer resetTestState()
	creator := testAddress("alice")
	fundRealm(10000000)

	// Bad commitment.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1000000}})
	assertAborts(t, cur, "64-char", func(cur realm) {
		CreateDuel(cur, "not-a-hash")
	})

	// Stake below minimum.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1000}})
	assertAborts(t, cur, "below minimum", func(cur realm) {
		CreateDuel(cur, commitFor("s"))
	})

	// No coins attached.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	assertAborts(t, cur, "attach exactly", func(cur realm) {
		CreateDuel(cur, commitFor("s"))
	})

	// Stake above maximum.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 20000000}})
	assertAborts(t, cur, "above maximum", func(cur realm) {
		CreateDuel(cur, commitFor("s"))
	})

	if DuelCount() != 0 {
		t.Fatalf("failed creates must not create duels")
	}
}

func TestFullDuelSettles(cur realm, t *testing.T) {
	defer resetTestState()
	creator := testAddress("alice")
	opponent := testAddress("bob")
	fundRealm(10000000)

	id := makeDuel(cur, t, creator, "alice-secret")
	joinDuel(cur, opponent, id, "bob-secret")
	d := duels[id]
	if d.Status != StatusCommitted {
		t.Fatalf("status %v, want COMMITTED", d.Status)
	}
	if d.RevealDeadline.IsZero() || !d.RevealDeadline.After(time.Now()) {
		t.Fatalf("reveal deadline not set in the future")
	}

	// Creator reveals first: no settlement yet.
	res := revealAs(cur, creator, id, "alice-secret")
	if !strings.Contains(res, "waiting") {
		t.Fatalf("unexpected first-reveal result: %q", res)
	}
	if duels[id].Status != StatusCommitted {
		t.Fatalf("duel settled after one reveal")
	}

	// Opponent reveals: settles.
	res = revealAs(cur, opponent, id, "bob-secret")
	if !strings.Contains(res, "both revealed") {
		t.Fatalf("unexpected second-reveal result: %q", res)
	}
	d = duels[id]
	if d.Status != StatusSettled && d.Status != StatusDraw {
		t.Fatalf("status %v, want SETTLED or DRAW", d.Status)
	}
	if d.DieCreator < 1 || d.DieCreator > 6 || d.DieOpponent < 1 || d.DieOpponent > 6 {
		t.Fatalf("dice out of range: %d-%d", d.DieCreator, d.DieOpponent)
	}
	// Realm pays the 2 GNOT pot from the issued 10M.
	if realmBalance() != 8000000 {
		t.Fatalf("realm balance %d after settlement, want 8000000", realmBalance())
	}
	if d.DieCreator == d.DieOpponent {
		// Draw: both stakes refunded.
		if balanceOf(creator) != 1000000 || balanceOf(opponent) != 1000000 {
			t.Fatalf("draw must refund both stakes")
		}
	} else {
		// Winner takes the 2 GNOT pot.
		var winner, loser address
		if d.DieCreator > d.DieOpponent {
			winner, loser = creator, opponent
		} else {
			winner, loser = opponent, creator
		}
		if d.Winner != winner {
			t.Fatalf("winner mismatch")
		}
		if balanceOf(winner) != 2000000 {
			t.Fatalf("winner balance %d, want 2000000", balanceOf(winner))
		}
		if balanceOf(loser) != 0 {
			t.Fatalf("loser balance %d, want 0", balanceOf(loser))
		}
		if WinsOf(winner) != 1 {
			t.Fatalf("winner wins %d, want 1", WinsOf(winner))
		}
	}
	if PlayedOf(creator) != 1 || PlayedOf(opponent) != 1 {
		t.Fatalf("played counts wrong")
	}
}

func TestTieRefunds(cur realm, t *testing.T) {
	defer resetTestState()
	creator := testAddress("alice")
	opponent := testAddress("bob")
	fundRealm(10000000)

	// Find two secrets whose dice tie (deterministic brute force).
	var sA, sB string
	found := false
	for i := 0; i < 200 && !found; i++ {
		for j := 0; j < 200 && !found; j++ {
			sA = "tie-a-" + itoa(i)
			sB = "tie-b-" + itoa(j)
			d1, d2 := dice(sA, sB)
			if d1 == d2 {
				found = true
			}
		}
	}
	if !found {
		t.Fatalf("could not find tying secrets")
	}

	id := makeDuel(cur, t, creator, sA)
	joinDuel(cur, opponent, id, sB)
	revealAs(cur, creator, id, sA)
	revealAs(cur, opponent, id, sB)
	d := duels[id]
	if d.Status != StatusDraw {
		t.Fatalf("status %v, want DRAW (dice %d-%d)", d.Status, d.DieCreator, d.DieOpponent)
	}
	if balanceOf(creator) != 1000000 || balanceOf(opponent) != 1000000 {
		t.Fatalf("draw must refund both stakes, got %d / %d", balanceOf(creator), balanceOf(opponent))
	}
	if WinsOf(creator) != 0 || WinsOf(opponent) != 0 {
		t.Fatalf("draw must not count as a win")
	}
}

func TestCancelRefunds(cur realm, t *testing.T) {
	defer resetTestState()
	creator := testAddress("alice")
	other := testAddress("mallory")
	fundRealm(10000000)

	id := makeDuel(cur, t, creator, "alice-secret")

	// Non-creator cannot cancel.
	testing.SetRealm(testing.NewUserRealm(other))
	testing.SetOriginSend(chain.Coins{})
	assertAborts(t, cur, "only the creator may cancel", func(cur realm) {
		CancelDuel(cur, id)
	})

	// Creator cancels: full refund.
	refund := cancelAs(cur, creator, id)
	if refund != 1000000 {
		t.Fatalf("refund %d, want 1000000", refund)
	}
	if balanceOf(creator) != 1000000 {
		t.Fatalf("creator balance %d, want 1000000", balanceOf(creator))
	}
	if duels[id].Status != StatusCancelled {
		t.Fatalf("status %v, want CANCELLED", duels[id].Status)
	}

	// Cancelling again fails.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	assertAborts(t, cur, "only an open duel", func(cur realm) {
		CancelDuel(cur, id)
	})

	// Cannot cancel after the opponent joined.
	id2 := makeDuel(cur, t, creator, "alice-secret-2")
	joinDuel(cur, other, id2, "mallory-secret")
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	assertAborts(t, cur, "only an open duel", func(cur realm) {
		CancelDuel(cur, id2)
	})
}

func TestJoinGuards(cur realm, t *testing.T) {
	defer resetTestState()
	creator := testAddress("alice")
	opponent := testAddress("bob")
	fundRealm(10000000)
	id := makeDuel(cur, t, creator, "alice-secret")

	// Creator cannot join their own duel.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1000000}})
	assertAborts(t, cur, "cannot join their own", func(cur realm) {
		JoinDuel(cur, id, commitFor("x"))
	})

	// Wrong stake.
	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 500000}})
	assertAborts(t, cur, "stake must equal", func(cur realm) {
		JoinDuel(cur, id, commitFor("bob-secret"))
	})

	// Bad commitment.
	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1000000}})
	assertAborts(t, cur, "64-char", func(cur realm) {
		JoinDuel(cur, id, "nope")
	})

	// Joining a missing duel.
	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1000000}})
	assertAborts(t, cur, "duel not found", func(cur realm) {
		JoinDuel(cur, 999, commitFor("bob-secret"))
	})

	// Second join after the duel is full.
	joinDuel(cur, opponent, id, "bob-secret")
	third := testAddress("carol")
	testing.SetRealm(testing.NewUserRealm(third))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1000000}})
	assertAborts(t, cur, "not open", func(cur realm) {
		JoinDuel(cur, id, commitFor("carol-secret"))
	})
}

func TestRevealGuards(cur realm, t *testing.T) {
	defer resetTestState()
	creator := testAddress("alice")
	opponent := testAddress("bob")
	third := testAddress("carol")
	fundRealm(10000000)
	id := makeDuel(cur, t, creator, "alice-secret")
	joinDuel(cur, opponent, id, "bob-secret")

	// Wrong secret.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	assertAborts(t, cur, "does not match", func(cur realm) {
		Reveal(cur, id, "wrong-secret")
	})

	// Third party cannot reveal.
	testing.SetRealm(testing.NewUserRealm(third))
	testing.SetOriginSend(chain.Coins{})
	assertAborts(t, cur, "only the two duelists", func(cur realm) {
		Reveal(cur, id, "alice-secret")
	})

	// Correct reveal, then double reveal.
	revealAs(cur, creator, id, "alice-secret")
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	assertAborts(t, cur, "already revealed", func(cur realm) {
		Reveal(cur, id, "alice-secret")
	})

	// Reveal on an open (not yet joined) duel fails.
	id2 := makeDuel(cur, t, creator, "alice-secret-2")
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	assertAborts(t, cur, "not awaiting reveals", func(cur realm) {
		Reveal(cur, id2, "alice-secret-2")
	})
}

func TestForfeit(cur realm, t *testing.T) {
	defer resetTestState()
	creator := testAddress("alice")
	opponent := testAddress("bob")
	fundRealm(10000000)
	id := makeDuel(cur, t, creator, "alice-secret")
	joinDuel(cur, opponent, id, "bob-secret")

	// Creator reveals; opponent goes silent.
	revealAs(cur, creator, id, "alice-secret")

	// Too early: forfeit not yet available.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	assertAborts(t, cur, "not passed yet", func(cur realm) {
		ClaimForfeit(cur, id)
	})

	// Fast-forward past the 1h reveal window (5s per height).
	testing.SkipHeights(721)

	// The silent player cannot claim.
	testing.SetRealm(testing.NewUserRealm(opponent))
	testing.SetOriginSend(chain.Coins{})
	assertAborts(t, cur, "only the player who revealed", func(cur realm) {
		ClaimForfeit(cur, id)
	})

	// The revealer takes the whole pot.
	pot := claimForfeitAs(cur, creator, id)
	if pot != 2000000 {
		t.Fatalf("pot %d, want 2000000", pot)
	}
	if balanceOf(creator) != 2000000 {
		t.Fatalf("creator balance %d, want 2000000", balanceOf(creator))
	}
	if duels[id].Status != StatusForfeited {
		t.Fatalf("status %v, want FORFEITED", duels[id].Status)
	}
	if duels[id].Winner != creator {
		t.Fatalf("forfeit winner mismatch")
	}
}

func TestRefundExpired(cur realm, t *testing.T) {
	defer resetTestState()
	creator := testAddress("alice")
	opponent := testAddress("bob")
	fundRealm(10000000)
	id := makeDuel(cur, t, creator, "alice-secret")
	joinDuel(cur, opponent, id, "bob-secret")

	// Too early.
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	assertAborts(t, cur, "not passed yet", func(cur realm) {
		RefundExpired(cur, id)
	})

	testing.SkipHeights(721)

	// Nobody revealed: both refunded.
	anyone := testAddress("carol")
	refundExpiredAs(cur, anyone, id)
	if balanceOf(creator) != 1000000 || balanceOf(opponent) != 1000000 {
		t.Fatalf("expired refund wrong: %d / %d", balanceOf(creator), balanceOf(opponent))
	}
	if duels[id].Status != StatusCancelled {
		t.Fatalf("status %v, want CANCELLED", duels[id].Status)
	}

	// RefundExpired refuses when someone revealed: use ClaimForfeit.
	id2 := makeDuel(cur, t, creator, "alice-secret-2")
	joinDuel(cur, opponent, id2, "bob-secret-2")
	revealAs(cur, creator, id2, "alice-secret-2")
	testing.SkipHeights(721)
	testing.SetRealm(testing.NewUserRealm(anyone))
	testing.SetOriginSend(chain.Coins{})
	assertAborts(t, cur, "ClaimForfeit instead", func(cur realm) {
		RefundExpired(cur, id2)
	})
}

func TestRenderAndQueries(cur realm, t *testing.T) {
	defer resetTestState()
	creator := testAddress("alice")
	opponent := testAddress("bob")
	fundRealm(10000000)

	home := Render("")
	if !strings.Contains(home, "Tavern Dice Duel") {
		t.Fatalf("home render missing title")
	}
	if !strings.Contains(home, "No duels yet") {
		t.Fatalf("home render must mention empty board")
	}

	id := makeDuel(cur, t, creator, "alice-secret")
	joinDuel(cur, opponent, id, "bob-secret")
	revealAs(cur, creator, id, "alice-secret")
	revealAs(cur, opponent, id, "bob-secret")

	if !strings.Contains(Render(""), "#1 [") {
		t.Fatalf("home render must list duel #1")
	}
	if !strings.Contains(Render(""), "Leaderboard") {
		t.Fatalf("home render must show leaderboard")
	}
	detail := Render("/1")
	if !strings.Contains(detail, "Duel #1") {
		t.Fatalf("detail render must show duel #1")
	}
	if !strings.Contains(Render("/999"), "Unknown duel") {
		t.Fatalf("unknown duel render wrong")
	}
	if !strings.Contains(Render("abc"), "Unknown duel") {
		t.Fatalf("bad path render wrong")
	}
	if !strings.Contains(Stats(), "duels: 1") {
		t.Fatalf("stats wrong: %q", Stats())
	}
	if !strings.Contains(GetDuel(id), "ugnot") {
		t.Fatalf("GetDuel must show stake")
	}
	if !strings.Contains(Leaderboard(), "W / 1 played") {
		t.Fatalf("leaderboard wrong: %q", Leaderboard())
	}
}
