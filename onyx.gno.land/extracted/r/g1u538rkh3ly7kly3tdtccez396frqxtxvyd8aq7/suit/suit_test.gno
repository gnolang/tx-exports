package suit

import (
	"strings"
	"testing"
)

// Test players — valid bech32 addresses taken from the Gno repo's own
// realm tests.
var (
	player1 = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	player2 = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
)

// resetState clears all realm state. Tests share one store, so every
// state-touching test must reset first.
func resetState() {
	rounds = 0
	totalWins = 0
	totalLosses = 0
	totalDraws = 0
	scores = map[address]Score{}
	lastPlayer = address("")
	lastPlayerPick = 0
	lastHousePick = 0
	lastResult = ""
}

// TestParseChoice verifies every accepted spelling and rejects junk.
func TestParseChoice(t *testing.T) {
	cases := []struct {
		in   string
		want int
		ok   bool
	}{
		{"rock", Rock, true},
		{"Rock", Rock, true},
		{"ROCK", Rock, true},
		{"r", Rock, true},
		{"paper", Paper, true},
		{"Paper", Paper, true},
		{"p", Paper, true},
		{"scissors", Scissors, true},
		{"Scissors", Scissors, true},
		{"s", Scissors, true},
		{"  rock  ", Rock, true},
		{"banana", 0, false},
		{"", 0, false},
		{"rocks", 0, false},
	}
	for _, c := range cases {
		got, ok := parseChoice(c.in)
		if ok != c.ok || (ok && got != c.want) {
			t.Fatalf("parseChoice(%q) = (%d, %v), want (%d, %v)", c.in, got, ok, c.want, c.ok)
		}
	}
}

// TestOutcome verifies all nine player-vs-house combinations.
func TestOutcome(t *testing.T) {
	// beats: rock > scissors, paper > rock, scissors > paper
	if got := outcome(Rock, Scissors); got != "win" {
		t.Fatalf("outcome(rock, scissors) = %q, want win", got)
	}
	if got := outcome(Paper, Rock); got != "win" {
		t.Fatalf("outcome(paper, rock) = %q, want win", got)
	}
	if got := outcome(Scissors, Paper); got != "win" {
		t.Fatalf("outcome(scissors, paper) = %q, want win", got)
	}
	if got := outcome(Rock, Paper); got != "lose" {
		t.Fatalf("outcome(rock, paper) = %q, want lose", got)
	}
	if got := outcome(Paper, Scissors); got != "lose" {
		t.Fatalf("outcome(paper, scissors) = %q, want lose", got)
	}
	if got := outcome(Scissors, Rock); got != "lose" {
		t.Fatalf("outcome(scissors, rock) = %q, want lose", got)
	}
	for _, c := range []int{Rock, Paper, Scissors} {
		if got := outcome(c, c); got != "draw" {
			t.Fatalf("outcome(%d, %d) = %q, want draw", c, c, got)
		}
	}
}

// TestHousePick verifies the house pick is deterministic, in range, and
// varies with both height and round.
func TestHousePick(t *testing.T) {
	if got := housePick(0, 100); got != 1 {
		t.Fatalf("housePick(0, 100) = %d, want 1", got)
	}
	if got := housePick(0, 100); got != housePick(0, 100) {
		t.Fatalf("housePick not deterministic")
	}
	seen := map[int]bool{}
	for h := int64(0); h < 30; h++ {
		p := housePick(0, h)
		if p < 0 || p > 2 {
			t.Fatalf("housePick(0, %d) = %d, out of range", h, p)
		}
		seen[p] = true
	}
	if len(seen) != 3 {
		t.Fatalf("housePick never produced all three picks over 30 heights")
	}
	if housePick(0, 100) == housePick(1, 100) && housePick(0, 100) == housePick(2, 100) {
		t.Fatalf("housePick does not vary with round")
	}
}

// TestPlay plays one round end-to-end: height 100, round 0 → house
// pick (100+0)%3 = 1 (paper). Player rock loses.
func TestPlay(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(player1))
	testing.SetHeight(100)
	got := Play(cross(cur), "rock")
	want := "Round 1: you played rock, house played paper — lose!"
	if got != want {
		t.Fatalf("Play() = %q, want %q", got, want)
	}
	if rounds != 1 {
		t.Fatalf("rounds = %d, want 1", rounds)
	}
	if totalLosses != 1 || totalWins != 0 || totalDraws != 0 {
		t.Fatalf("totals = win %d / lose %d / draw %d, want 0/1/0", totalWins, totalLosses, totalDraws)
	}
	if s := ScoreOf(player1); s != "Wins: 0 | Losses: 1 | Draws: 0" {
		t.Fatalf("ScoreOf(player1) = %q, want losses 1", s)
	}
	if lr := LastRound(); !strings.Contains(lr, "rock") || !strings.Contains(lr, "paper") || !strings.Contains(lr, "lose") {
		t.Fatalf("LastRound() = %q, want rock/paper/lose", lr)
	}
}

// TestPlayMultipleRounds plays three rounds with two players at
// different heights and checks the global and per-player scores.
//
//	R1: h=100 r=0 → house (100)%3=1 paper; player1 rock → lose
//	R2: h=101 r=1 → house (102)%3=0 rock; player1 paper → win
//	R3: h=103 r=2 → house (105)%3=0 rock; player2 rock → draw
func TestPlayMultipleRounds(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(player1))
	testing.SetHeight(100)
	Play(cross(cur), "rock")
	testing.SetHeight(101)
	Play(cross(cur), "paper")
	testing.SetRealm(testing.NewUserRealm(player2))
	testing.SetHeight(103)
	Play(cross(cur), "rock")
	if rounds != 3 {
		t.Fatalf("rounds = %d, want 3", rounds)
	}
	if totalWins != 1 || totalLosses != 1 || totalDraws != 1 {
		t.Fatalf("totals = win %d / lose %d / draw %d, want 1/1/1", totalWins, totalLosses, totalDraws)
	}
	if s := ScoreOf(player1); s != "Wins: 1 | Losses: 1 | Draws: 0" {
		t.Fatalf("ScoreOf(player1) = %q, want 1/1/0", s)
	}
	if s := ScoreOf(player2); s != "Wins: 0 | Losses: 0 | Draws: 1" {
		t.Fatalf("ScoreOf(player2) = %q, want 0/0/1", s)
	}
	if lr := LastRound(); !strings.Contains(lr, "Round 3") || !strings.Contains(lr, "draw") {
		t.Fatalf("LastRound() = %q, want Round 3 / draw", lr)
	}
}

// TestPlayInvalidChoice verifies a bad choice aborts. A panic from a
// cross-realm call cannot be caught with recover(); Gno provides
// revive() for that (see gno.land/p/nt/uassert/v0).
func TestPlayInvalidChoice(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(player1))
	testing.SetHeight(100)
	r := revive(func() { Play(cross(cur), "banana") })
	if r == nil {
		t.Fatal("Play(\"banana\") should abort")
	}
	if r != "invalid choice: use rock, paper, or scissors" {
		t.Fatalf("abort value = %v, want invalid choice message", r)
	}
	if rounds != 0 {
		t.Fatalf("rounds = %d after invalid choice, want 0", rounds)
	}
}

// TestRender verifies the gnoweb page shows the scoreboard and the
// empty state before any round.
func TestRender(t *testing.T) {
	resetState()
	out := Render("")
	if !strings.Contains(out, "Rock-Paper-Scissors") {
		t.Fatalf("Render() missing title: %q", out)
	}
	if !strings.Contains(out, "Rounds: 0") {
		t.Fatalf("Render() missing empty scoreboard: %q", out)
	}
	if !strings.Contains(out, "No rounds played yet.") {
		t.Fatalf("Render() missing empty last-round text: %q", out)
	}
	rounds = 5
	totalWins = 2
	totalLosses = 2
	totalDraws = 1
	out = Render("")
	if !strings.Contains(out, "Rounds: 5") || !strings.Contains(out, "Players won: 2") {
		t.Fatalf("Render() missing played scoreboard: %q", out)
	}
}
