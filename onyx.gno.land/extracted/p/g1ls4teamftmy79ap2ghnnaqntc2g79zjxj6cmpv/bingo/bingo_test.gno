package bingo

import (
	"crypto/sha256"
	"strconv"
	"testing"
)

const (
	org   = "g1organiser"
	alice = "g1alice"
	bob   = "g1bob"
	carol = "g1carol"
)

func seed(i int) [32]byte {
	return sha256.Sum256([]byte("bingonight-test-seed/" + strconv.Itoa(i)))
}

func mustGame(t *testing.T) *Game {
	t.Helper()
	g, err := NewGame(7, org, 50_000_000, 1000)
	if err != "" {
		t.Fatalf("NewGame: %s", err)
	}
	return g
}

func mustJoin(t *testing.T, g *Game, player string) Card {
	t.Helper()
	card, err := g.Join(player)
	if err != "" {
		t.Fatalf("Join(%s): %s", player, err)
	}
	return card
}

func mustDraw(t *testing.T, g *Game, i int) int {
	t.Helper()
	n, err := g.ApplyDraw(seed(i))
	if err != "" {
		t.Fatalf("ApplyDraw #%d: %s", i, err)
	}
	return n
}

// --- card derivation ---

func TestDeriveCardDeterministic(t *testing.T) {
	a := DeriveCard(7, alice)
	for i := 0; i < 3; i++ {
		if DeriveCard(7, alice) != a {
			t.Fatal("same inputs produced a different card")
		}
	}
}

func TestDeriveCardDistinctPerPlayerAndGame(t *testing.T) {
	seen := map[Card]string{}
	for _, p := range []string{alice, bob, carol, org, "g1dave", "g1erin"} {
		c := DeriveCard(7, p)
		if other, dup := seen[c]; dup {
			t.Fatalf("players %s and %s share a card", other, p)
		}
		seen[c] = p
	}
	if DeriveCard(8, alice) == DeriveCard(7, alice) {
		t.Fatal("different games produced the same card for one player")
	}
}

func TestCardShape(t *testing.T) {
	for _, p := range []string{alice, bob, carol} {
		card := DeriveCard(7, p)
		if card[2][2] != 0 {
			t.Fatalf("%s: centre is %d, want free (0)", p, card[2][2])
		}
		for col := 0; col < 5; col++ {
			inCol := map[int]bool{}
			for row := 0; row < 5; row++ {
				n := card[row][col]
				if row == 2 && col == 2 {
					continue
				}
				if n < col*15+1 || n > col*15+15 {
					t.Fatalf("%s: %d out of range for column %d", p, n, col)
				}
				if inCol[n] {
					t.Fatalf("%s: %d repeats in column %d", p, n, col)
				}
				inCol[n] = true
			}
		}
	}
}

// --- game setup and joining ---

func TestNewGameValidation(t *testing.T) {
	if _, err := NewGame(1, "", 100, 1000); err == "" {
		t.Fatal("empty organiser accepted")
	}
	if _, err := NewGame(1, org, 0, 1000); err == "" {
		t.Fatal("zero prize accepted")
	}
	if _, err := NewGame(1, org, -5, 1000); err == "" {
		t.Fatal("negative prize accepted")
	}
	if _, err := NewGame(1, org, 100, 0); err == "" {
		t.Fatal("round 0 accepted")
	}
}

func TestJoinReturnsDerivedCard(t *testing.T) {
	g := mustGame(t)
	card := mustJoin(t, g, alice)
	if card != DeriveCard(g.ID, alice) {
		t.Fatal("join card differs from the derived card")
	}
	if got, ok := g.CardOf(alice); !ok || got != card {
		t.Fatal("CardOf does not return the join card")
	}
	if !g.IsPlayer(alice) || g.IsPlayer(bob) {
		t.Fatal("IsPlayer wrong")
	}
}

func TestJoinTwiceRejectedNoReroll(t *testing.T) {
	g := mustGame(t)
	first := mustJoin(t, g, alice)
	if _, err := g.Join(alice); err == "" {
		t.Fatal("second join accepted: card could be re-rolled")
	}
	got, _ := g.CardOf(alice)
	if got != first {
		t.Fatal("card changed after a rejected re-join")
	}
	if len(g.Players) != 1 {
		t.Fatal("player registered twice")
	}
}

func TestJoinAfterDrawRejected(t *testing.T) {
	g := mustGame(t)
	mustJoin(t, g, alice)
	mustDraw(t, g, 0)
	if _, err := g.Join(bob); err == "" {
		t.Fatal("join after the first draw accepted")
	}
}

// --- draws ---

func TestNextRoundSequence(t *testing.T) {
	g := mustGame(t)
	if g.NextRound() != 1000 {
		t.Fatalf("first draw round = %d, want 1000", g.NextRound())
	}
	mustDraw(t, g, 0)
	if g.NextRound() != 1001 {
		t.Fatalf("second draw round = %d, want 1001", g.NextRound())
	}
	mustDraw(t, g, 1)
	if g.NextRound() != 1002 {
		t.Fatalf("third draw round = %d, want 1002", g.NextRound())
	}
}

func TestDrawNeverRepeatsAndCoversPool(t *testing.T) {
	g := mustGame(t)
	mustJoin(t, g, alice)
	seen := map[int]bool{}
	for i := 0; i < MaxDraws; i++ {
		n := mustDraw(t, g, i)
		if n < 1 || n > MaxDraws {
			t.Fatalf("draw %d out of range", n)
		}
		if seen[n] {
			t.Fatalf("number %d drawn twice", n)
		}
		seen[n] = true
		if !g.IsDrawn(n) {
			t.Fatalf("IsDrawn(%d) false right after the draw", n)
		}
	}
	if len(seen) != MaxDraws {
		t.Fatal("75 draws did not cover the whole pool")
	}
	if _, err := g.ApplyDraw(seed(999)); err == "" {
		t.Fatal("76th draw accepted")
	}
}

// --- claims ---

func TestClaimWithNoDrawsRejected(t *testing.T) {
	g := mustGame(t)
	mustJoin(t, g, alice)
	if _, err := g.Claim(alice); err == "" {
		t.Fatal("claim with no line accepted")
	}
}

func TestClaimWithIncompleteLineRejected(t *testing.T) {
	g := mustGame(t)
	mustJoin(t, g, alice)
	// A handful of draws cannot complete a line on any card: a line needs
	// at least 4 drawn numbers (through the free centre).
	for i := 0; i < 3; i++ {
		mustDraw(t, g, i)
	}
	if g.WinningLine(alice) >= 0 {
		t.Fatal("test setup wrong: line complete after 3 draws")
	}
	if _, err := g.Claim(alice); err == "" {
		t.Fatal("claim with an incomplete line accepted")
	}
}

func TestClaimByNonPlayerRejected(t *testing.T) {
	g := mustGame(t)
	mustJoin(t, g, alice)
	for i := 0; i < MaxDraws; i++ {
		mustDraw(t, g, i)
	}
	if _, err := g.Claim(bob); err == "" {
		t.Fatal("claim by a non-player accepted")
	}
}

// drawUntilLine draws until player holds a complete line and returns the
// number of draws used. With fixed seeds this is deterministic.
func drawUntilLine(t *testing.T, g *Game, player string) int {
	t.Helper()
	for i := 0; i < MaxDraws; i++ {
		mustDraw(t, g, i)
		if g.WinningLine(player) >= 0 {
			return i + 1
		}
	}
	t.Fatal("no line after drawing the whole pool")
	return -1
}

func TestFirstValidClaimPaysPotAndEndsGame(t *testing.T) {
	g := mustGame(t)
	mustJoin(t, g, alice)
	mustJoin(t, g, bob)
	drawUntilLine(t, g, alice)

	payout, err := g.Claim(alice)
	if err != "" {
		t.Fatalf("Claim: %s", err)
	}
	if payout != g.Prize {
		t.Fatalf("payout = %d, want the whole pot %d", payout, g.Prize)
	}
	if g.Winner != alice {
		t.Fatalf("winner = %q, want %q", g.Winner, alice)
	}
	if g.Phase != PhaseEnded {
		t.Fatal("game not ended after a valid claim")
	}
}

func TestSecondClaimRejected(t *testing.T) {
	g := mustGame(t)
	mustJoin(t, g, alice)
	mustJoin(t, g, bob)
	// Draw the whole pool: both cards hold lines, so only the game-ended
	// guard can stop the second claim.
	for i := 0; i < MaxDraws; i++ {
		mustDraw(t, g, i)
	}
	if _, err := g.Claim(alice); err != "" {
		t.Fatalf("first Claim: %s", err)
	}
	if _, err := g.Claim(bob); err == "" {
		t.Fatal("second claim accepted after the game ended")
	}
	if _, err := g.Claim(alice); err == "" {
		t.Fatal("repeat claim by the winner accepted")
	}
}

func TestDrawAfterGameEndRejected(t *testing.T) {
	g := mustGame(t)
	mustJoin(t, g, alice)
	drawUntilLine(t, g, alice)
	if _, err := g.Claim(alice); err != "" {
		t.Fatalf("Claim: %s", err)
	}
	if _, err := g.ApplyDraw(seed(4242)); err == "" {
		t.Fatal("draw after the game ended accepted")
	}
}

// --- refund ---

func TestRefundGuards(t *testing.T) {
	g := mustGame(t)
	mustJoin(t, g, alice)
	if _, err := g.Refund(org); err == "" {
		t.Fatal("refund before the draws are exhausted accepted")
	}
	for i := 0; i < MaxDraws; i++ {
		mustDraw(t, g, i)
	}
	if _, err := g.Refund(alice); err == "" {
		t.Fatal("refund by a non-organiser accepted")
	}
	amount, err := g.Refund(org)
	if err != "" {
		t.Fatalf("Refund: %s", err)
	}
	if amount != g.Prize {
		t.Fatalf("refund = %d, want %d", amount, g.Prize)
	}
	if !g.Refunded || g.Phase != PhaseEnded {
		t.Fatal("game not marked refunded/ended after refund")
	}
	if _, err := g.Claim(alice); err == "" {
		t.Fatal("claim after refund accepted")
	}
}
