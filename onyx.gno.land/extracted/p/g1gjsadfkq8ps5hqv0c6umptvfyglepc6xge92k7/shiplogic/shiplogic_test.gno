package shiplogic

import (
	"testing"
	"time"
)

func TestDayNumber(t *testing.T) {
	cases := []struct {
		unixSec int64
		want    int64
	}{
		{0, 0},
		{86399, 0},
		{86400, 1},
		{1767225600, 20454}, // 2026-01-01 00:00:00 UTC
		{1767311999, 20454}, // 2026-01-01 23:59:59 UTC
		{1767312000, 20455}, // 2026-01-02 00:00:00 UTC
	}
	for _, c := range cases {
		if got := DayNumber(c.unixSec); got != c.want {
			t.Fatalf("DayNumber(%d) = %d, want %d", c.unixSec, got, c.want)
		}
	}
}

func TestToday(t *testing.T) {
	ts := time.Unix(1767225600+3600, 0) // 2026-01-01 01:00 UTC
	if got := Today(ts); got != 20454 {
		t.Fatalf("Today = %d, want 20454", got)
	}
}

func TestFormatDay(t *testing.T) {
	if got := FormatDay(0); got != "1970-01-01" {
		t.Fatalf("FormatDay(0) = %q, want 1970-01-01", got)
	}
	if got := FormatDay(20454); got != "2026-01-01" {
		t.Fatalf("FormatDay(20454) = %q, want 2026-01-01", got)
	}
}

func TestApplyCheckInFirst(t *testing.T) {
	streak, dup := ApplyCheckIn(NoDay, 0, 100)
	if dup {
		t.Fatal("first check-in must not be a duplicate")
	}
	if streak != 1 {
		t.Fatalf("first check-in streak = %d, want 1", streak)
	}
}

func TestApplyCheckInConsecutive(t *testing.T) {
	streak, dup := ApplyCheckIn(100, 1, 101)
	if dup || streak != 2 {
		t.Fatalf("got streak=%d dup=%v, want 2/false", streak, dup)
	}
	streak, dup = ApplyCheckIn(101, 2, 102)
	if dup || streak != 3 {
		t.Fatalf("got streak=%d dup=%v, want 3/false", streak, dup)
	}
}

func TestApplyCheckInGapResets(t *testing.T) {
	// Miss exactly one day: the chain is broken.
	streak, dup := ApplyCheckIn(100, 7, 102)
	if dup || streak != 1 {
		t.Fatalf("got streak=%d dup=%v, want 1/false", streak, dup)
	}
	// Miss many days: same result.
	streak, dup = ApplyCheckIn(100, 7, 365)
	if dup || streak != 1 {
		t.Fatalf("got streak=%d dup=%v, want 1/false", streak, dup)
	}
}

func TestApplyCheckInSameDayDuplicate(t *testing.T) {
	streak, dup := ApplyCheckIn(100, 4, 100)
	if !dup {
		t.Fatal("same-day check-in must be a duplicate")
	}
	if streak != 4 {
		t.Fatalf("duplicate must not change streak, got %d, want 4", streak)
	}
}

func TestApplyCheckInOutOfOrder(t *testing.T) {
	streak, dup := ApplyCheckIn(100, 4, 99)
	if !dup || streak != 4 {
		t.Fatalf("got streak=%d dup=%v, want 4/true", streak, dup)
	}
}

func TestLiveStreak(t *testing.T) {
	if got := LiveStreak(NoDay, 0, 100); got != 0 {
		t.Fatalf("no check-ins: got %d, want 0", got)
	}
	if got := LiveStreak(100, 5, 100); got != 5 {
		t.Fatalf("checked in today: got %d, want 5", got)
	}
	if got := LiveStreak(100, 5, 101); got != 5 {
		t.Fatalf("checked in yesterday: got %d, want 5", got)
	}
	if got := LiveStreak(100, 5, 102); got != 0 {
		t.Fatalf("two days ago: streak expired, got %d, want 0", got)
	}
}

func TestCheckInPoints(t *testing.T) {
	cases := []struct {
		streak int64
		want   int64
	}{
		{0, 10},
		{1, 10},
		{2, 11},
		{5, 14},
		{11, 20},
		{12, 20}, // bonus capped
		{100, 20},
	}
	for _, c := range cases {
		if got := CheckInPoints(c.streak); got != c.want {
			t.Fatalf("CheckInPoints(%d) = %d, want %d", c.streak, got, c.want)
		}
	}
	if KudosPoints != 5 {
		t.Fatalf("KudosPoints = %d, want 5", KudosPoints)
	}
}
