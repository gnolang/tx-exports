package taverndice

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestRollDiceRange(cur realm, t *testing.T) {
	// Every die must be 1-6, for many different seeds.
	seeds := []string{"alice|1|1|player", "bob|2|3|keeper", "x", "long-seed-string-12345", ""}
	for _, s := range seeds {
		d := rollDice(s)
		for _, v := range d {
			if v < 1 || v > 6 {
				t.Fatalf("seed %q produced out-of-range die %d: %v", s, v, d)
			}
		}
	}
	// Same seed -> same roll (deterministic).
	if rollDice("same") != rollDice("same") {
		t.Fatal("same seed gave different rolls")
	}
	// Different seeds almost always differ.
	if rollDice("aaa") == rollDice("bbb") && rollDice("ccc") == rollDice("ddd") {
		t.Fatal("different seeds unexpectedly gave identical rolls")
	}
}

func TestScoreRoundWinStreak(t *testing.T) {
	p := &Player{addr: testutils.TestAddress("alice")}
	// Win 1: 10 points, streak 1.
	if pts := scoreRound(p, "win", false); pts != 10 || p.points != 10 || p.streak != 1 || p.mugs != 1 {
		t.Fatalf("win 1: pts=%d points=%d streak=%d mugs=%d", pts, p.points, p.streak, p.mugs)
	}
	// Win 2: 10 points, streak 2.
	if pts := scoreRound(p, "win", false); pts != 10 || p.streak != 2 {
		t.Fatalf("win 2: pts=%d streak=%d", pts, p.streak)
	}
	// Win 3: streak x2 -> 20 points.
	if pts := scoreRound(p, "win", false); pts != 20 || p.points != 40 {
		t.Fatalf("win 3: pts=%d points=%d", pts, p.points)
	}
	// Win 4: still x2 -> 20 points.
	if pts := scoreRound(p, "win", false); pts != 20 {
		t.Fatalf("win 4: pts=%d", pts)
	}
	// Win 5: streak x3 -> 30 points.
	if pts := scoreRound(p, "win", false); pts != 30 || p.bestStreak != 5 {
		t.Fatalf("win 5: pts=%d bestStreak=%d", pts, p.bestStreak)
	}
	// Happy hour doubles: win 6 at streak 6 -> 30*2 = 60.
	if pts := scoreRound(p, "win", true); pts != 60 {
		t.Fatalf("happy win: pts=%d", pts)
	}
	// A loss resets the streak but keeps points.
	if pts := scoreRound(p, "lose", false); pts != 0 || p.streak != 0 || p.losses != 1 {
		t.Fatalf("lose: pts=%d streak=%d losses=%d", pts, p.streak, p.losses)
	}
	// A draw pays 2 points.
	if pts := scoreRound(p, "draw", false); pts != 2 || p.draws != 1 {
		t.Fatalf("draw: pts=%d draws=%d", pts, p.draws)
	}
}

func TestRollFreeRound(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	before := TotalRounds()
	out := Roll(cross(cur))
	after := TotalRounds()
	if after != before+1 {
		t.Fatalf("expected rounds %d -> %d, got %d", before, before+1, after)
	}
	p := PlayerStats(alice)
	if p == nil {
		t.Fatal("alice has no player record after rolling")
	}
	if p.wins+p.losses+p.draws != 1 {
		t.Fatalf("expected exactly 1 outcome, got w=%d l=%d d=%d", p.wins, p.losses, p.draws)
	}
	if !strings.Contains(out, "rolled") {
		t.Fatalf("unexpected roll output: %q", out)
	}
	// Free round never touches the pot.
	if Pot() != 0 {
		t.Fatalf("free round changed the pot: %d", Pot())
	}
}

func TestRollMultiplePlayers(cur realm, t *testing.T) {
	for _, name := range []string{"alice", "bob", "carol"} {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress(name)))
		Roll(cross(cur))
	}
	if TotalRounds() < 3 {
		t.Fatalf("expected >= 3 rounds, got %d", TotalRounds())
	}
	top := Leaderboard(10)
	if len(top) != 3 {
		t.Fatalf("expected 3 players on the leaderboard, got %d", len(top))
	}
	// Leaderboard is sorted best-first by points.
	for i := 1; i < len(top); i++ {
		if top[i].points > top[i-1].points {
			t.Fatal("leaderboard not sorted by points")
		}
	}
	// Render shows the board and the players.
	got := Render("")
	if !strings.Contains(got, "Leaderboard") || !strings.Contains(got, "Recent rounds") {
		t.Fatal("render missing sections")
	}
	for _, name := range []string{"alice", "bob", "carol"} {
		if !strings.Contains(got, testutils.TestAddress(name).String()) {
			t.Fatalf("render missing player %s", name)
		}
	}
}

func TestLeaderboardCap(t *testing.T) {
	// 12 players with increasing points; Leaderboard(10) returns 10, best first.
	players = nil
	for i := 0; i < 12; i++ {
		players = append(players, &Player{addr: testutils.TestAddress("p"), points: int64(i)})
	}
	top := Leaderboard(10)
	if len(top) != 10 {
		t.Fatalf("expected 10, got %d", len(top))
	}
	if top[0].points != 11 || top[9].points != 2 {
		t.Fatalf("unexpected leaderboard order: first=%d last=%d", top[0].points, top[9].points)
	}
	players = nil
}
