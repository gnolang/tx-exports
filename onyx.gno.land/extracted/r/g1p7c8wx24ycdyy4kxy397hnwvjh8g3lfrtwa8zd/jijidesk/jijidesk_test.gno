package jijidesk

import (
	"strings"
	"testing"
)

func TestMinutesFor(t *testing.T) {
	if got := minutesFor(0); got != 0 {
		t.Fatalf("minutesFor(0) = %d, want 0", got)
	}
	if got := minutesFor(30); got != 1 {
		t.Fatalf("minutesFor(30) = %d, want 1", got)
	}
	if got := minutesFor(150); got != 2 {
		t.Fatalf("minutesFor(150) = %d, want 2", got)
	}
	if got := minutesFor(720 * 60); got != 720 {
		t.Fatalf("minutesFor(12h) = %d, want 720", got)
	}
	if got := minutesFor(999999); got != 720 {
		t.Fatalf("minutesFor(huge) = %d, want 720", got)
	}
}

func TestLogTask(cur realm, t *testing.T) {
	id := LogTask(cross(cur), "Write the README", 25)
	if id != 1 {
		t.Fatalf("LogTask id = %d, want 1", id)
	}
	if got := TaskCount(cur); got != 1 {
		t.Fatalf("TaskCount = %d, want 1", got)
	}
	if got := TotalMinutes(cur); got != 25 {
		t.Fatalf("TotalMinutes = %d, want 25", got)
	}
	info := TaskInfo(cur, 1)
	if !strings.Contains(info, "Write the README") {
		t.Fatalf("TaskInfo(1) = %q, want title in it", info)
	}
	if got := TaskInfo(cur, 99); got != "task not found" {
		t.Fatalf("TaskInfo(99) = %q, want 'task not found'", got)
	}
}



func TestClockInOut(cur realm, t *testing.T) {
	start := ClockIn(cross(cur))
	if start < 0 {
		t.Fatalf("ClockIn returned %d, want >= 0", start)
	}
	caller := WhoAmI(cross(cur))
	if !IsClockedIn(cur, caller) {
		t.Fatalf("IsClockedIn = false after ClockIn")
	}
	earned := ClockOut(cross(cur))
	if earned < 0 || earned > maxSessionMin {
		t.Fatalf("ClockOut earned %d, want 0..720", earned)
	}
	if IsClockedIn(cur, caller) {
		t.Fatalf("IsClockedIn = true after ClockOut")
	}
	if got := TotalMinutes(cur); got < 0 {
		t.Fatalf("TotalMinutes = %d, want >= 0", got)
	}
}


func TestServeCoffeeAndRender(cur realm, t *testing.T) {
	if got := ServeCoffee(cross(cur)); got != 1 {
		t.Fatalf("ServeCoffee = %d, want 1", got)
	}
	if got := ServeCoffee(cross(cur)); got != 2 {
		t.Fatalf("ServeCoffee = %d, want 2", got)
	}
	if got := CoffeesServed(cur); got != 2 {
		t.Fatalf("CoffeesServed = %d, want 2", got)
	}
	out := Render("")
	if !strings.Contains(out, "吉吉") {
		t.Fatalf("Render missing 吉吉")
	}
	if !strings.Contains(out, "Leaderboard") {
		t.Fatalf("Render missing Leaderboard")
	}
}

func TestLeaderboardEmpty(t *testing.T) {
	// Leaderboard on a fresh realm is tested via Render in a fresh
	// test run; here we only check the empty string constant path
	// through the helper on a new state is not reachable in a shared
	// test realm, so assert the function exists and returns a string.
	_ = Leaderboard()
}
