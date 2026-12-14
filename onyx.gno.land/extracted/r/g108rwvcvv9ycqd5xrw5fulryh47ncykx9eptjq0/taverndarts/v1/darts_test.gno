package taverndarts

import (
	"strings"
	"testing"
	"time"

	"chain"
	"chain/banker"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// resetState puts the realm back to its fresh-deploy state so each test
// starts from the same place. Realm globals persist across test functions
// in one binary, so tests must not depend on run order.
func resetState() {
	matches = nil
	players = nil
	randState = 0
}

func TestCreateJoinThrow(cur realm, t *testing.T) {
	resetState()
	randState = 42
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	id, err := CreateMatch(cross(cur))
	if err != nil {
		t.Fatalf("CreateMatch: %v", err)
	}
	if id != 1 {
		t.Fatalf("first match id = %d, want 1", id)
	}
	if MatchCount() != 1 {
		t.Fatalf("MatchCount = %d, want 1", MatchCount())
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	if err := JoinMatch(cross(cur), id); err != nil {
		t.Fatalf("JoinMatch: %v", err)
	}
	m := getMatch(id)
	if m.Status != StatusActive {
		t.Fatalf("match status = %d, want active (%d)", m.Status, StatusActive)
	}

	// Alice throws her three darts; the turn must pass to Bob.
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 0; i < DartsPerTurn; i++ {
		pts, err := ThrowDart(cross(cur), id, 20)
		if err != nil {
			t.Fatalf("ThrowDart: %v", err)
		}
		if pts < 0 || pts > 20 {
			t.Fatalf("throw scored %d, want 0-20", pts)
		}
	}
	if m.Turn != 1 || m.DartsLeft != DartsPerTurn {
		t.Fatalf("after Alice's turn: turn=%d dartsLeft=%d, want turn=1 dartsLeft=%d", m.Turn, m.DartsLeft, DartsPerTurn)
	}
	if m.Throws != 3 {
		t.Fatalf("Throws = %d, want 3", m.Throws)
	}

	// Bob throws his three darts; the turn must come back to Alice.
	testing.SetRealm(testing.NewUserRealm(bob))
	for i := 0; i < DartsPerTurn; i++ {
		if _, err := ThrowDart(cross(cur), id, 20); err != nil {
			t.Fatalf("ThrowDart: %v", err)
		}
	}
	if m.Turn != 0 || m.DartsLeft != DartsPerTurn {
		t.Fatalf("after Bob's turn: turn=%d dartsLeft=%d, want turn=0 dartsLeft=%d", m.Turn, m.DartsLeft, DartsPerTurn)
	}
	if m.Score1+m.Score2 <= 0 {
		t.Fatalf("no points scored at all, scores %d-%d", m.Score1, m.Score2)
	}
}

func TestThrowWrongTurn(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	id, err := CreateMatch(cross(cur))
	if err != nil {
		t.Fatalf("CreateMatch: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := JoinMatch(cross(cur), id); err != nil {
		t.Fatalf("JoinMatch: %v", err)
	}

	// It is Alice's turn; Bob throwing must fail.
	testing.SetRealm(testing.NewUserRealm(bob))
	if _, err := ThrowDart(cross(cur), id, 20); err == nil {
		t.Fatal("Bob threw out of turn and got no error")
	}
}

func TestInvalidTarget(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	id, err := CreateMatch(cross(cur))
	if err != nil {
		t.Fatalf("CreateMatch: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := JoinMatch(cross(cur), id); err != nil {
		t.Fatalf("JoinMatch: %v", err)
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	for _, target := range []int{0, 21, 26, -5} {
		if _, err := ThrowDart(cross(cur), id, target); err == nil {
			t.Fatalf("target %d accepted, want error", target)
		}
	}
	// The bull (25) is a legal target.
	if _, err := ThrowDart(cross(cur), id, BullTarget); err != nil {
		t.Fatalf("bull target refused: %v", err)
	}
}

func TestJoinOwnMatch(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")

	testing.SetRealm(testing.NewUserRealm(alice))
	id, err := CreateMatch(cross(cur))
	if err != nil {
		t.Fatalf("CreateMatch: %v", err)
	}
	if err := JoinMatch(cross(cur), id); err == nil {
		t.Fatal("creator joined their own match and got no error")
	}
}

func TestMatchFinishes(cur realm, t *testing.T) {
	resetState()
	randState = 7
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	id, err := CreateMatch(cross(cur))
	if err != nil {
		t.Fatalf("CreateMatch: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := JoinMatch(cross(cur), id); err != nil {
		t.Fatalf("JoinMatch: %v", err)
	}

	m := getMatch(id)
	thrown := 0
	for m.Status != StatusFinished && thrown < 300 {
		var thrower address
		if m.Turn == 0 {
			thrower = alice
		} else {
			thrower = bob
		}
		testing.SetRealm(testing.NewUserRealm(thrower))
		if _, err := ThrowDart(cross(cur), id, 20); err != nil {
			t.Fatalf("ThrowDart: %v", err)
		}
		thrown++
	}
	if m.Status != StatusFinished {
		t.Fatalf("match not finished after %d throws, scores %d-%d", thrown, m.Score1, m.Score2)
	}
	if m.Winner != alice && m.Winner != bob {
		t.Fatalf("winner %s is neither player", m.Winner.String())
	}
	winnerScore := m.Score1
	if m.Winner == bob {
		winnerScore = m.Score2
	}
	if winnerScore < WinScore {
		t.Fatalf("winner score %d, want at least %d", winnerScore, WinScore)
	}
	pa := findPlayer(alice)
	pb := findPlayer(bob)
	if pa.Played != 1 || pb.Played != 1 {
		t.Fatalf("played counts %d/%d, want 1/1", pa.Played, pb.Played)
	}
	if pa.Wins+pb.Wins != 1 {
		t.Fatalf("total wins %d, want 1", pa.Wins+pb.Wins)
	}
}

func TestSetName(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")

	testing.SetRealm(testing.NewUserRealm(alice))
	if err := SetName(cross(cur), "Alice"); err != nil {
		t.Fatalf("SetName: %v", err)
	}
	if got := displayName(alice); got != "Alice" {
		t.Fatalf("displayName = %q, want Alice", got)
	}
	for _, bad := range []string{"", "this-name-is-way-too-long-for-the-board-123", "Bad!Name", "tab\tname"} {
		if err := SetName(cross(cur), bad); err == nil {
			t.Fatalf("name %q accepted, want error", bad)
		}
	}
}

func TestRender(cur realm, t *testing.T) {
	resetState()
	got := Render("")
	for _, want := range []string{"# Tavern Darts", "No players yet", "None. Call CreateMatch()", "No finished matches yet"} {
		if !strings.Contains(got, want) {
			t.Fatalf("empty render missing %q:\n%s", want, got)
		}
	}

	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	if _, err := CreateMatch(cross(cur)); err != nil {
		t.Fatalf("CreateMatch: %v", err)
	}
	if err := SetName(cross(cur), "Alice"); err != nil {
		t.Fatalf("SetName: %v", err)
	}
	got = Render("")
	for _, want := range []string{"Match #1", "Alice", "is waiting", "Leaderboard"} {
		if !strings.Contains(got, want) {
			t.Fatalf("render after CreateMatch missing %q:\n%s", want, got)
		}
	}
}

// --- v1: wagers, rematches, refunds, stats, render paths ---------------

// realmAddr is this package's own address, where stakes are escrowed.
func realmAddr() address {
	return chain.PackageAddress("gno.land/r/g108rwvcvv9ycqd5xrw5fulryh47ncykx9eptjq0/taverndarts/v1")
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

// fundEscrow issues test coins to the realm. In gno test, SetOriginSend
// only mocks the send envelope; it does not move coins, so payouts need
// the escrow funded explicitly (same pattern as the atomicswap example).
func fundEscrow(amount int64) {
	testing.IssueCoins(realmAddr(), chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func sendStake(amount int64) {
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func clearStake() {
	testing.SetOriginSend(chain.Coins{})
}

// playToFinish throws 20s for whoever's turn it is until the match ends.
func playToFinish(cur realm, t *testing.T, id int, alice, bob address) {
	t.Helper()
	clearStake()
	m := getMatch(id)
	for thrown := 0; m.Status != StatusFinished && thrown < 300; thrown++ {
		thrower := alice
		if m.Turn == 1 {
			thrower = bob
		}
		testing.SetRealm(testing.NewUserRealm(thrower))
		if _, err := ThrowDart(cross(cur), id, 20); err != nil {
			t.Fatalf("ThrowDart: %v", err)
		}
	}
	if m.Status != StatusFinished {
		t.Fatalf("match %d not finished, scores %d-%d", id, m.Score1, m.Score2)
	}
}

func TestWagerMatchPayout(cur realm, t *testing.T) {
	resetState()
	randState = 11
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	stake := int64(1000000) // 1 GNOT
	fundEscrow(2 * stake)

	testing.SetRealm(testing.NewUserRealm(alice))
	sendStake(stake)
	id := CreateWagerMatch(cross(cur))
	clearStake()
	m := getMatch(id)
	if m.Stake != stake || m.Status != StatusOpen {
		t.Fatalf("wager match stake=%d status=%d, want %d/open", m.Stake, m.Status, stake)
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	sendStake(stake)
	if err := JoinMatch(cross(cur), id); err != nil {
		t.Fatalf("JoinMatch wager: %v", err)
	}
	clearStake()

	aliceBefore := balanceOf(alice)
	bobBefore := balanceOf(bob)
	playToFinish(cur, t, id, alice, bob)

	if !m.Settled {
		t.Fatal("wager match finished but pot not settled")
	}
	winner, loser := alice, bob
	winnerBefore, loserBefore := aliceBefore, bobBefore
	if m.Winner == bob {
		winner, loser = bob, alice
		winnerBefore, loserBefore = bobBefore, aliceBefore
	}
	if got := balanceOf(winner) - winnerBefore; got != 2*stake {
		t.Fatalf("winner paid %d ugnot, want pot %d", got, 2*stake)
	}
	if got := balanceOf(loser) - loserBefore; got != 0 {
		t.Fatalf("loser balance moved by %d, want 0", got)
	}
	wp := findPlayer(winner)
	if wp.PotWon != 2*stake || wp.Streak != 1 || wp.BestStreak != 1 {
		t.Fatalf("winner stats pot=%d streak=%d best=%d", wp.PotWon, wp.Streak, wp.BestStreak)
	}
	if wp.BestScore < WinScore {
		t.Fatalf("winner BestScore %d, want >= %d", wp.BestScore, WinScore)
	}
	if lp := findPlayer(loser); lp.Streak != 0 {
		t.Fatalf("loser streak %d, want 0", lp.Streak)
	}
	if len(m.History) != m.Throws || m.Throws == 0 {
		t.Fatalf("history %d entries for %d throws", len(m.History), m.Throws)
	}
	last := m.History[len(m.History)-1]
	if last.Score1 != m.Score1 || last.Score2 != m.Score2 {
		t.Fatalf("last history score %d-%d, match %d-%d", last.Score1, last.Score2, m.Score1, m.Score2)
	}
}

func TestWagerJoinWrongStakePanics(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	sendStake(1000000)
	id := CreateWagerMatch(cross(cur))

	// Too little: must panic so the coins revert instead of being trapped.
	testing.SetRealm(testing.NewUserRealm(bob))
	sendStake(500000)
	uassert.AbortsWithMessage(t, cur, "wager match: send exactly 1000000ugnot to join", func() {
		JoinMatch(cross(cur), id)
	})
	// Nothing sent: also refused.
	clearStake()
	uassert.AbortsWithMessage(t, cur, "wager match: send exactly 1000000ugnot to join", func() {
		JoinMatch(cross(cur), id)
	})
	if m := getMatch(id); m.Status != StatusOpen {
		t.Fatalf("match status %d after refused joins, want open", m.Status)
	}

	// Creating a wager with no stake, and sending coins to a friendly
	// entry point, are both refused.
	testing.SetRealm(testing.NewUserRealm(alice))
	clearStake()
	uassert.AbortsWithMessage(t, cur, "send your stake with the call, e.g. -send 1000000ugnot", func() {
		CreateWagerMatch(cross(cur))
	})
	sendStake(1000)
	uassert.AbortsWithMessage(t, cur, "do not send coins with this call", func() {
		CreateMatch(cross(cur))
	})
	clearStake()
}

func TestCancelWagerRefund(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	stake := int64(2000000)
	fundEscrow(stake)

	testing.SetRealm(testing.NewUserRealm(alice))
	sendStake(stake)
	id := CreateWagerMatch(cross(cur))
	clearStake()

	// Only the creator can cancel.
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := CancelMatch(cross(cur), id); err == nil {
		t.Fatal("non-creator cancelled the match")
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	before := balanceOf(alice)
	if err := CancelMatch(cross(cur), id); err != nil {
		t.Fatalf("CancelMatch: %v", err)
	}
	m := getMatch(id)
	if m.Status != StatusCancelled || !m.Settled {
		t.Fatalf("status=%d settled=%v, want cancelled/settled", m.Status, m.Settled)
	}
	if got := balanceOf(alice) - before; got != stake {
		t.Fatalf("creator refunded %d, want %d", got, stake)
	}
	// A cancelled match cannot be joined, and cannot be cancelled twice.
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := JoinMatch(cross(cur), id); err == nil {
		t.Fatal("joined a cancelled match")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if err := CancelMatch(cross(cur), id); err == nil {
		t.Fatal("cancelled twice")
	}
}

func TestStalledRefund(cur realm, t *testing.T) {
	resetState()
	randState = 3
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")
	stake := int64(1000000)
	fundEscrow(2 * stake)

	testing.SetRealm(testing.NewUserRealm(alice))
	sendStake(stake)
	id := CreateWagerMatch(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	sendStake(stake)
	if err := JoinMatch(cross(cur), id); err != nil {
		t.Fatalf("JoinMatch: %v", err)
	}
	clearStake()

	// Not stalled yet.
	testing.SetRealm(testing.NewUserRealm(carol))
	if err := ClaimStalledRefund(cross(cur), id); err == nil {
		t.Fatal("stalled refund claimed on a fresh match")
	}

	// Age the match past the timeout; a third party may trigger refunds.
	m := getMatch(id)
	m.LastActionAt = time.Now().Unix() - StallTimeoutSeconds - 1
	aliceBefore, bobBefore := balanceOf(alice), balanceOf(bob)
	if err := ClaimStalledRefund(cross(cur), id); err != nil {
		t.Fatalf("ClaimStalledRefund: %v", err)
	}
	if m.Status != StatusCancelled || !m.Settled {
		t.Fatalf("status=%d settled=%v, want cancelled/settled", m.Status, m.Settled)
	}
	if got := balanceOf(alice) - aliceBefore; got != stake {
		t.Fatalf("alice refunded %d, want %d", got, stake)
	}
	if got := balanceOf(bob) - bobBefore; got != stake {
		t.Fatalf("bob refunded %d, want %d", got, stake)
	}
}

func TestRematch(cur realm, t *testing.T) {
	resetState()
	randState = 5
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	testing.SetRealm(testing.NewUserRealm(alice))
	id, err := CreateMatch(cross(cur))
	if err != nil {
		t.Fatalf("CreateMatch: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := JoinMatch(cross(cur), id); err != nil {
		t.Fatalf("JoinMatch: %v", err)
	}
	playToFinish(cur, t, id, alice, bob)

	// A third party cannot call the rematch; a player can.
	testing.SetRealm(testing.NewUserRealm(carol))
	if _, err := CreateRematch(cross(cur), id); err == nil {
		t.Fatal("third party created a rematch")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	rid, err := CreateRematch(cross(cur), id)
	if err != nil {
		t.Fatalf("CreateRematch: %v", err)
	}
	rm := getMatch(rid)
	if rm.RematchOf != id || rm.Invited != bob || rm.Player1 != alice {
		t.Fatalf("rematch of=%d invited=%s p1=%s", rm.RematchOf, rm.Invited.String(), rm.Player1.String())
	}
	// The seat is reserved: Carol cannot take it, Bob can.
	testing.SetRealm(testing.NewUserRealm(carol))
	if err := JoinMatch(cross(cur), rid); err == nil {
		t.Fatal("carol took the reserved rematch seat")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := JoinMatch(cross(cur), rid); err != nil {
		t.Fatalf("bob JoinMatch rematch: %v", err)
	}
	// Head to head reflects the finished first match.
	wa, wb := headToHead(alice, bob)
	if wa+wb != 1 {
		t.Fatalf("head to head %d-%d, want one finished match", wa, wb)
	}
}

func TestRenderPaths(cur realm, t *testing.T) {
	resetState()
	randState = 9
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	if err := SetName(cross(cur), "Alice"); err != nil {
		t.Fatalf("SetName: %v", err)
	}
	id, err := CreateMatch(cross(cur))
	if err != nil {
		t.Fatalf("CreateMatch: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := JoinMatch(cross(cur), id); err != nil {
		t.Fatalf("JoinMatch: %v", err)
	}
	playToFinish(cur, t, id, alice, bob)

	board := Render("")
	for _, want := range []string{"# Tavern Darts", "Leaderboard", "streak", "bullseyes", "Recent results"} {
		if !strings.Contains(board, want) {
			t.Fatalf("board missing %q:\n%s", want, board)
		}
	}
	matchPage := Render("match/1")
	for _, want := range []string{"# Match #1", "finished", "Winner:", "## Throws", "aimed 20"} {
		if !strings.Contains(matchPage, want) {
			t.Fatalf("match page missing %q:\n%s", want, matchPage)
		}
	}
	playerPage := Render("player/" + alice.String())
	for _, want := range []string{"# Alice", "Head to head", "vs ", "Bullseyes:", "Recent matches"} {
		if !strings.Contains(playerPage, want) {
			t.Fatalf("player page missing %q:\n%s", want, playerPage)
		}
	}
	if got := Render("match/99"); !strings.Contains(got, "No such match") {
		t.Fatalf("match/99 = %q", got)
	}
	if got := Render("player/g1nobody"); !strings.Contains(got, "No such player") {
		t.Fatalf("unknown player = %q", got)
	}
	if got := Render("bogus/<script>"); strings.Contains(got, "<script>") {
		t.Fatalf("unknown path echoed raw input: %q", got)
	}
}
