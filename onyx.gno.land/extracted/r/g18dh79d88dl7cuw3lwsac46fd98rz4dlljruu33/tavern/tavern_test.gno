package tavern

import (
	"strings"
	"testing"
)

func TestPointsAndSeason(t *testing.T) {
	if PointsFor(1) != 6 || PointsFor(6) != 1 || PointsFor(7) != 0 || PointsFor(0) != 0 {
		t.Fatal("points")
	}
	if SeasonOf(13) != 1 || SeasonOf(14) != 2 || SeasonOf(0) != 0 {
		t.Fatal("season")
	}
}

func TestHashes(t *testing.T) {
	if len(hashOf("crane", "x")) != 64 || hashOf("crane", "x") == hashOf("crane", "y") {
		t.Fatal("hashOf")
	}
	if sha("a") != "ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb" {
		t.Fatal("sha known vector")
	}
	if !isLower5("crane") || isLower5("Crane") || isLower5("cran") {
		t.Fatal("isLower5")
	}
}

func TestRollsDeterministicAndFair(t *testing.T) {
	a1, b1 := Rolls("s1", "s2", 0)
	a2, b2 := Rolls("s1", "s2", 0)
	if a1 != a2 || b1 != b2 {
		t.Fatal("not deterministic")
	}
	counts := [7]int{}
	for i := 0; i < 600; i++ {
		a, b := Rolls("x"+strings.Repeat("y", i%7), "z"+string(rune('a'+i%26)), i)
		if a < 1 || a > 6 || b < 1 || b > 6 {
			t.Fatal("range")
		}
		counts[a]++
	}
	for k := 1; k <= 6; k++ {
		if counts[k] < 50 {
			t.Fatalf("face %d too rare: %d", k, counts[k])
		}
	}
}

func TestDuelResolution(t *testing.T) {
	duels = nil
	d := &Duel{ID: 0, A: "g1a", B: "g1b", SecretA: "sa", SecretB: "sb"}
	duels = append(duels, d)
	resolveDuel(d)
	if !d.Done || d.Winner == "" {
		t.Fatal("not resolved")
	}
	if d.RollA > d.RollB && d.Winner != "g1a" {
		t.Fatal("A should win")
	}
	if d.RollB > d.RollA && d.Winner != "g1b" {
		t.Fatal("B should win")
	}
}

func TestSeasonStandingsOrder(t *testing.T) {
	addPoints(99, "gA", 2)
	addPoints(99, "gB", 5)
	addPoints(99, "gA", 4)
	rows := standings(99)
	if len(rows) != 2 || rows[0].addr != "gA" || rows[0].pts != 6 || rows[1].pts != 5 {
		t.Fatalf("standings %v", rows)
	}
}

func TestSettleSolveStreak(t *testing.T) {
	settleSolve("gS", 10, 3)
	settleSolve("gS", 11, 1)
	settleSolve("gS", 13, 2)
	p := players["gS"]
	if p.Streak != 1 || p.BestStreak != 2 || p.Wins != 3 || p.Solves[3] != 1 || p.Solves[1] != 1 {
		t.Fatalf("player %+v", *p)
	}
	if seasonPts["1:gS"] != 6+0 && seasonPts["1:gS"] == 0 {
		t.Fatal("season points")
	}
}

func TestRenderPages(t *testing.T) {
	for _, p := range []string{"", "season", "stats", "duels", "gS", "nobody"} {
		if Render(p) == "" {
			t.Fatal("empty render " + p)
		}
	}
	if !strings.Contains(Render("stats"), "Solves by number") {
		t.Fatal("stats page")
	}
}
