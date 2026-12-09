package matchdaypool

import (
	"chain"
	"chain/banker"
	"crypto/bech32"
	"strconv"
	"strings"
	"testing"
	"time"
)

// This test file is deliberately self-contained: it uses only the
// embedded "testing" stdlib plus small local helpers below. The usual
// gno.land/p/nt/testutils and uassert helpers are NOT imported, because
// `gno test` fetches gno.land/p/... packages from the chain RPC
// (rpc.gno.land) and that fetch fails in this sandbox with a TLS error.
// The helpers here mirror the ones those packages provide.

// resetTestState clears realm state between tests. Each test defers it,
// mirroring the atomicswap example.
func resetTestState() {
	matches = nil
	nextMatchID = 1
}

// pkgAddr is this realm's on-chain address, used to fund it in tests.
// In tests, SetOriginSend does not actually credit the realm, so the pot
// is simulated with testing.IssueCoins, exactly as the atomicswap tests do.
func pkgAddr() address {
	return chain.PackageAddress("gno.land/r/matchdaypool")
}

// testAddress builds a deterministic test address from a short name.
// It is a copy of testutils.TestAddress (gno.land/p/nt/testutils/v0),
// which cannot be imported here (see the note at the top of this file).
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

// --- local assertion helpers (stand-ins for uassert) ---

func assertEqualInt(t *testing.T, want, got int, msg string) {
	t.Helper()
	if want != got {
		t.Errorf("%s: want %d, got %d", msg, want, got)
	}
}

func assertEqualInt64(t *testing.T, want, got int64, msg string) {
	t.Helper()
	if want != got {
		t.Errorf("%s: want %d, got %d", msg, want, got)
	}
}

func assertEqualString(t *testing.T, want, got, msg string) {
	t.Helper()
	if want != got {
		t.Errorf("%s: want %q, got %q", msg, want, got)
	}
}

func assertEqualAddress(t *testing.T, want, got address, msg string) {
	t.Helper()
	if want != got {
		t.Errorf("%s: want %s, got %s", msg, string(want), string(got))
	}
}

func assertTrue(t *testing.T, cond bool, msg string) {
	t.Helper()
	if !cond {
		t.Errorf("expected true: %s", msg)
	}
}

// assertAbortsWithMessage runs f and requires it to panic with exactly
// msg. It mirrors uassert.AbortsWithMessage, using Gno's revive builtin
// to capture the panic value.
func assertAbortsWithMessage(t *testing.T, want string, f func()) {
	t.Helper()
	r := revive(f)
	if r == nil {
		t.Errorf("expected abort with %q, but the call did not abort", want)
		return
	}
	got, ok := r.(string)
	if !ok {
		t.Errorf("expected abort with %q, but got a non-string panic value", want)
		return
	}
	if got != want {
		t.Errorf("expected abort with %q, got %q", want, got)
	}
}

// --- test helpers ---

// createTestMatch creates a match as creator and returns its id.
func createTestMatch(cur realm, creator address, kickoff int64) int {
	testing.SetRealm(testing.NewUserRealm(creator))
	return CreateMatch(cross(cur), "Arsenal", "Chelsea", kickoff)
}

// placeTestBet places a bet of amount ugnot as bettor.
func placeTestBet(cur realm, bettor address, matchID, outcome int, amount int64) {
	testing.SetRealm(testing.NewUserRealm(bettor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
	PlaceBet(cross(cur), matchID, outcome)
}

// balanceOf reads an address's ugnot balance in tests.
func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

// futureKickoff is 2 hours after the test framework's fixed "now".
func futureKickoff() int64 {
	return time.Now().Add(2 * time.Hour).Unix()
}

// moveKickoffToPast rewrites a stored match's kickoff to the past, so
// settle-after-kickoff behaviour can be tested without waiting. The test
// framework's clock is fixed, so this white-box step is the only way.
func moveKickoffToPast(id int) {
	matches[mustMatchIndex(id)].Kickoff = time.Now().Add(-1 * time.Hour).Unix()
}

func TestCreateMatch(cur realm, t *testing.T) {
	defer resetTestState()

	creator := testAddress("creator")
	kickoff := futureKickoff()

	id := createTestMatch(cur, creator, kickoff)
	assertEqualInt(t, 1, id, "first match id")
	assertEqualInt(t, 1, MatchCount(), "match count after create")

	m := GetMatch(id)
	assertEqualString(t, "Arsenal", m.Home, "home team")
	assertEqualString(t, "Chelsea", m.Away, "away team")
	assertEqualInt64(t, kickoff, m.Kickoff, "kickoff")
	assertEqualAddress(t, creator, m.Creator, "creator")
	assertEqualInt(t, StatusOpen, m.Status, "status")
	assertEqualInt(t, -1, m.Result, "result unset")
	assertEqualInt64(t, 0, m.Pot, "empty pot")

	// Invalid creations abort.
	testing.SetRealm(testing.NewUserRealm(creator))
	assertAbortsWithMessage(t, "invalid home team name", func() {
		CreateMatch(cross(cur), "", "Chelsea", kickoff)
	})
	assertAbortsWithMessage(t, "invalid home team name", func() {
		// Markdown/HTML syntax in a team name must not reach Render.
		CreateMatch(cross(cur), "Arsenal [x](https://evil.example)", "Chelsea", kickoff)
	})
	assertAbortsWithMessage(t, "teams must differ", func() {
		CreateMatch(cross(cur), "Arsenal", "Arsenal", kickoff)
	})
	assertAbortsWithMessage(t, "kickoff must be in the future", func() {
		CreateMatch(cross(cur), "Arsenal", "Chelsea", time.Now().Add(-1*time.Hour).Unix())
	})
}

func TestPlaceBet(cur realm, t *testing.T) {
	defer resetTestState()

	creator := testAddress("creator")
	bob := testAddress("bob")
	carol := testAddress("carol")
	dave := testAddress("dave")

	id := createTestMatch(cur, creator, futureKickoff())

	placeTestBet(cur, bob, id, OutcomeHome, 100)
	placeTestBet(cur, carol, id, OutcomeDraw, 200)
	placeTestBet(cur, dave, id, OutcomeAway, 300)

	m := GetMatch(id)
	assertEqualInt64(t, 600, m.Pot, "pot after three bets")
	assertEqualInt(t, 3, len(m.Bets), "bet count")
	assertEqualAddress(t, bob, m.Bets[0].Bettor, "first bettor")
	assertEqualInt(t, OutcomeHome, m.Bets[0].Outcome, "first bet outcome")
	assertEqualInt64(t, 100, m.Bets[0].Amount, "first bet amount")

	// Unknown match, invalid outcome and zero stake all abort.
	assertAbortsWithMessage(t, "match not found", func() {
		placeTestBet(cur, bob, 999, OutcomeHome, 100)
	})
	assertAbortsWithMessage(t, "invalid outcome", func() {
		placeTestBet(cur, bob, id, 3, 100)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	assertAbortsWithMessage(t, "only ugnot accepted", func() {
		PlaceBet(cross(cur), id, OutcomeHome)
	})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 0}})
	assertAbortsWithMessage(t, "stake must be positive ugnot", func() {
		PlaceBet(cross(cur), id, OutcomeHome)
	})

	// A bet after kickoff aborts.
	moveKickoffToPast(id)
	assertAbortsWithMessage(t, "kickoff has passed", func() {
		placeTestBet(cur, bob, id, OutcomeHome, 100)
	})
}

func TestSettleWithWinners(cur realm, t *testing.T) {
	defer resetTestState()

	creator := testAddress("creator")
	alice := testAddress("alice")
	bob := testAddress("bob")
	carol := testAddress("carol")

	id := createTestMatch(cur, creator, futureKickoff())
	placeTestBet(cur, alice, id, OutcomeHome, 100)
	placeTestBet(cur, bob, id, OutcomeHome, 100)
	placeTestBet(cur, carol, id, OutcomeAway, 100)

	// The realm must actually hold the pot for payouts to move.
	testing.IssueCoins(pkgAddr(), chain.Coins{{Denom: "ugnot", Amount: 300}})

	// Only the creator may settle, and only after kickoff.
	testing.SetRealm(testing.NewUserRealm(alice))
	assertAbortsWithMessage(t, "only the match creator can settle", func() {
		SettleMatch(cross(cur), id, OutcomeHome)
	})
	testing.SetRealm(testing.NewUserRealm(creator))
	assertAbortsWithMessage(t, "match has not kicked off yet", func() {
		SettleMatch(cross(cur), id, OutcomeHome)
	})

	moveKickoffToPast(id)
	testing.SetRealm(testing.NewUserRealm(creator))
	SettleMatch(cross(cur), id, OutcomeHome)

	// Home winners split the 300ugnot pot: 150 each. Carol gets nothing.
	assertEqualInt64(t, 150, balanceOf(alice), "alice payout")
	assertEqualInt64(t, 150, balanceOf(bob), "bob payout")
	assertEqualInt64(t, 0, balanceOf(carol), "carol payout")

	m := GetMatch(id)
	assertEqualInt(t, StatusSettled, m.Status, "status after settle")
	assertEqualInt(t, OutcomeHome, m.Result, "result after settle")

	// Settling twice aborts.
	assertAbortsWithMessage(t, "match already settled", func() {
		SettleMatch(cross(cur), id, OutcomeHome)
	})
}

func TestSettleNoWinnerRefund(cur realm, t *testing.T) {
	defer resetTestState()

	creator := testAddress("creator")
	alice := testAddress("alice")
	bob := testAddress("bob")

	id := createTestMatch(cur, creator, futureKickoff())
	placeTestBet(cur, alice, id, OutcomeHome, 100)
	placeTestBet(cur, bob, id, OutcomeHome, 250)

	testing.IssueCoins(pkgAddr(), chain.Coins{{Denom: "ugnot", Amount: 350}})

	// An invalid result aborts even before kickoff.
	testing.SetRealm(testing.NewUserRealm(creator))
	assertAbortsWithMessage(t, "invalid result", func() {
		SettleMatch(cross(cur), id, 5)
	})

	// Nobody bet on the away win, so both stakes are refunded in full.
	moveKickoffToPast(id)
	SettleMatch(cross(cur), id, OutcomeAway)
	assertEqualInt64(t, 100, balanceOf(alice), "alice refund")
	assertEqualInt64(t, 250, balanceOf(bob), "bob refund")
	assertEqualInt64(t, 0, balanceOf(pkgAddr()), "realm empty after refund")
}

func TestSettleDustStaysInRealm(cur realm, t *testing.T) {
	defer resetTestState()

	creator := testAddress("creator")
	alice := testAddress("alice")
	bob := testAddress("bob")
	carol := testAddress("carol")

	id := createTestMatch(cur, creator, futureKickoff())
	placeTestBet(cur, alice, id, OutcomeHome, 100)
	placeTestBet(cur, bob, id, OutcomeHome, 50)
	placeTestBet(cur, carol, id, OutcomeAway, 100)

	testing.IssueCoins(pkgAddr(), chain.Coins{{Denom: "ugnot", Amount: 250}})

	moveKickoffToPast(id)
	testing.SetRealm(testing.NewUserRealm(creator))
	SettleMatch(cross(cur), id, OutcomeHome)

	// Pot 250, winners staked 150: alice 100*250/150 = 166, bob 50*250/150 = 83.
	// 166 + 83 = 249, so 1ugnot of integer-division dust stays in the realm.
	assertEqualInt64(t, 166, balanceOf(alice), "alice payout with dust")
	assertEqualInt64(t, 83, balanceOf(bob), "bob payout with dust")
	assertEqualInt64(t, 0, balanceOf(carol), "carol payout with dust")
	assertEqualInt64(t, 1, balanceOf(pkgAddr()), "dust left in realm")
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()

	assertTrue(t, strings.Contains(Render(""), "No matches yet"), "empty render lists no matches")

	creator := testAddress("creator")
	id := createTestMatch(cur, creator, futureKickoff())

	list := Render("")
	assertTrue(t, strings.Contains(list, "Arsenal"), "list shows home team")
	assertTrue(t, strings.Contains(list, "Chelsea"), "list shows away team")
	assertTrue(t, strings.Contains(list, "open"), "list shows open status")
	assertTrue(t, strings.Contains(list, "0ugnot"), "list shows empty pot")

	detail := Render("/" + strconv.Itoa(id))
	assertTrue(t, strings.Contains(detail, "Arsenal vs Chelsea"), "detail shows fixture")
	assertTrue(t, strings.Contains(detail, "Pot: 0ugnot"), "detail shows pot")

	assertEqualString(t, "Match not found.", Render("/999"), "unknown match render")
}
