package tavernkit

import "testing"

func TestDayOf(t *testing.T) {
	if got := DayOf(0); got != 0 {
		t.Fatalf("DayOf(0) = %d, want 0", got)
	}
	if got := DayOf(86400*3 + 5); got != 3 {
		t.Fatalf("DayOf = %d, want 3", got)
	}
}

func TestStreakAfter(t *testing.T) {
	if got := StreakAfter(10, 10, 5); got != 5 {
		t.Fatalf("same day: got %d, want 5", got)
	}
	if got := StreakAfter(10, 11, 5); got != 6 {
		t.Fatalf("next day: got %d, want 6", got)
	}
	if got := StreakAfter(10, 13, 5); got != 1 {
		t.Fatalf("gap: got %d, want 1", got)
	}
	if got := StreakAfter(0, 1, 0); got != 1 {
		t.Fatalf("first check-in: got %d, want 1", got)
	}
}

func TestPointsForStreak(t *testing.T) {
	if got := PointsForStreak(1); got != 10 {
		t.Fatalf("streak 1: got %d, want 10", got)
	}
	if got := PointsForStreak(2); got != 12 {
		t.Fatalf("streak 2: got %d, want 12", got)
	}
	if got := PointsForStreak(100); got != 30 {
		t.Fatalf("streak 100 (capped): got %d, want 30", got)
	}
	if got := PointsForStreak(0); got != 10 {
		t.Fatalf("streak 0: got %d, want 10", got)
	}
}
