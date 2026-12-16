package elo

import "testing"

func eq(t *testing.T, name string, want, got int64) {
	if want != got {
		t.Errorf("%s: want %d, got %d", name, want, got)
	}
}

func TestExpected(t *testing.T) {
	eq(t, "equal ratings", 5000, Expected(1000, 1000))
	eq(t, "table entry", 7597, Expected(1200, 1000))
	eq(t, "weaker side", 2403, Expected(1000, 1200))
	eq(t, "interpolated", 5143, Expected(1010, 1000))
	eq(t, "capped", 9901, Expected(2500, 1000))
	eq(t, "capped weaker", 99, Expected(1000, 2500))
}

func TestDelta(t *testing.T) {
	eq(t, "even win", 16, Delta(1000, 1000, Win))
	eq(t, "even loss", -16, Delta(1000, 1000, Loss))
	eq(t, "even draw", 0, Delta(1000, 1000, Draw))
	eq(t, "favourite wins", 8, Delta(1200, 1000, Win))
	eq(t, "underdog loses", -8, Delta(1000, 1200, Loss))
	eq(t, "upset", 24, Delta(1000, 1200, Win))
	eq(t, "favourite loses", -24, Delta(1200, 1000, Loss))
}

func TestTeamRating(t *testing.T) {
	eq(t, "average", 1050, TeamRating([]int64{1000, 1100}))
	eq(t, "rounded down", 1000, TeamRating([]int64{1000, 1001}))
}
