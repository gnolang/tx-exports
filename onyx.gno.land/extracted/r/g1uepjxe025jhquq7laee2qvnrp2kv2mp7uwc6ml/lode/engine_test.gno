package lode

import "testing"

// The same caves and routes are checked in web/engine.test.mjs, so the app's
// preview and the realm's referee can never disagree.
var vectors = []struct {
	day   int
	cave  string
	route string
	score int
}{
	{20000, "#.##.Gg#g.#####o#.#..###g...#..####...####.#E###...........#o.#S.g########.g.#..#", "RRDRLUURRURRDUUUUUULRDDRRDD", 72},
	{20785, "..####..E.###G#....###.#o#.###.#....#g....g.g#.g.####.S..#..###.....#..g.##o#.###", "RRDRDULUULURRRRRUUULLRRRRU", 64},
	{20786, "########..#######E#.#.#.##g####.g#..#####....#.#.#G...###.o.g.gS...##..##.##g##o#", "RRRRDUURUUUDRDDRDDUURUUUUU", 84},
}

func TestCaveMatchesTheApp(t *testing.T) {
	for _, v := range vectors {
		if got := Cave(v.day); got != v.cave {
			t.Fatalf("day %d: cave\n%s\nwant\n%s", v.day, got, v.cave)
		}
	}
}

func TestBestRoutesScore(t *testing.T) {
	for _, v := range vectors {
		res, err := Simulate(v.cave, v.route)
		if err != "" {
			t.Fatalf("day %d: %s", v.day, err)
		}
		if res.Status != Escaped || res.Score != v.score {
			t.Fatalf("day %d: got %s %d, want escaped %d", v.day, res.Status, res.Score, v.score)
		}
	}
}

func TestEveryCaveIsEscapable(t *testing.T) {
	for d := 20000; d < 20060; d++ {
		c := Cave(d)
		if len(c) != W*H {
			t.Fatalf("day %d: cave has %d cells", d, len(c))
		}
		s := shortest(c)
		if s < 9 || s > 14 {
			t.Fatalf("day %d: shortest path %d", d, s)
		}
	}
}

func TestRuleBreakersAreRefused(t *testing.T) {
	c := vectors[0].cave // start on row 7, column 0
	for route, want := range map[string]string{
		"":     "empty route",
		"L":    "the route walks out of the cave",
		"RX":   "use only the letters U, D, L and R",
		"R":    "the route stops before the ladder",
		"DDDD": "the route walks out of the cave",
	} {
		if _, err := Simulate(c, route); err != want {
			t.Fatalf("route %q: got %q, want %q", route, err, want)
		}
	}
	// Three swings into rock with only two picks.
	if _, err := Simulate(c, "RRRRRR"); err != "no pick swings left to break the rock" {
		t.Fatalf("picks: got %q", err)
	}
	// Moving on after the ladder.
	if _, err := Simulate(c, vectors[0].route+"L"); err != "the route keeps going after the ladder" {
		t.Fatalf("after ladder: got %q", err)
	}
}

func TestLanternRunsOut(t *testing.T) {
	c := vectors[0].cave
	// Pace back and forth until the oil is gone.
	route := ""
	for i := 0; i < 15; i++ {
		route += "RL"
	}
	res, err := Simulate(c, route)
	if err != "" || res.Status != LanternOut || res.Score != 0 {
		t.Fatalf("got %q %s %d", err, res.Status, res.Score)
	}
}
