package guessdaily2

import (
	"strings"
	"testing"
)

// In tests, init runs without a user caller, so owner is empty.
// Each test adopts a known owner address directly (same-package
// assignment) and drives callers with testing.SetOriginCaller.
// Day numbers increase across tests and each test uses its own
// player, so the suite passes whether or not realm state is shared
// between test functions.

var (
	testOwner   = address("g180rdcvad3u2ar2tnndmxx0ev72ut27zlnu3372")
	testPlayerA = address("g1skl80cuz8zq3lul9pgz5pc35l2pfzgxgfpsqkx")
	testPlayerB = address("g1ej0qca5ptsw9kfr64ey8jvfy9eacga6mpj2z0y")
)

func asOwner(cur realm) {
	owner = testOwner
	testing.SetOriginCaller(testOwner)
}

// Before the first SetDay the realm is in its waiting state:
// guessing is closed with a clear message and Render says so.
func TestWaitingForDay(cur realm, t *testing.T) {
	if DayActive() {
		t.Fatalf("expected no active day before first SetDay")
	}
	testing.SetOriginCaller(testPlayerA)
	if got := Guess(cross(cur), 42); got != "error: no active day yet — waiting for the owner to start the day" {
		t.Fatalf("expected waiting error, got %q", got)
	}
	if r := Render(""); !strings.Contains(r, "Waiting for the next day") {
		t.Fatalf("render missing waiting status: %q", r)
	}
	if got := StatsOf(testPlayerA); !strings.Contains(got, "no games played yet") {
		t.Fatalf("expected empty stats, got %q", got)
	}
}

// Full day flow: hints, win, points, stats, leaderboard, render.
func TestDayFlowAndPoints(cur realm, t *testing.T) {
	asOwner(cur)
	if got := SetDay(cross(cur), 1, 42); got != "day 1 started" {
		t.Fatalf("expected 'day 1 started', got %q", got)
	}
	if !DayActive() || Day() != 1 {
		t.Fatalf("expected active day 1, got active=%v day=%d", DayActive(), Day())
	}

	testing.SetOriginCaller(testPlayerA)
	if got := Guess(cross(cur), 0); got != "error: guess a number between 1 and 100" {
		t.Fatalf("expected range error, got %q", got)
	}
	if got := Guess(cross(cur), 50); got != "too high" {
		t.Fatalf("expected 'too high', got %q", got)
	}
	if got := Guess(cross(cur), 30); got != "too low" {
		t.Fatalf("expected 'too low', got %q", got)
	}
	// Win in 3 guesses: 100 - 5*2 = 90 points, streak 1.
	if got := Guess(cross(cur), 42); got != "correct! you won in 3 guesses (+90 points, streak 1)" {
		t.Fatalf("expected win message, got %q", got)
	}
	if got := Guess(cross(cur), 42); got != "you already won today" {
		t.Fatalf("expected 'you already won today', got %q", got)
	}
	if Attempts(cross(cur)) != 3 || TotalGuesses() != 3 {
		t.Fatalf("expected 3 attempts/total, got %d/%d", Attempts(cross(cur)), TotalGuesses())
	}
	if PlayersToday() != 1 || WinnersToday() != 1 {
		t.Fatalf("expected 1 player/1 winner, got %d/%d", PlayersToday(), WinnersToday())
	}
	if lb := Leaderboard(); !strings.Contains(lb, "3 guesses (+90 points)") {
		t.Fatalf("leaderboard missing winner: %q", lb)
	}
	if ms := MyStats(cross(cur)); !strings.Contains(ms, "90 points") ||
		!strings.Contains(ms, "1 wins") || !strings.Contains(ms, "best 3") ||
		!strings.Contains(ms, "streak 1") {
		t.Fatalf("unexpected stats: %q", ms)
	}
	r := Render("")
	for _, want := range []string{"Day 1 is live", "Today's winners",
		"Recent guesses", "All-time leaderboard", "How scoring works"} {
		if !strings.Contains(r, want) {
			t.Fatalf("render missing %q", want)
		}
	}
}

// Streaks build on consecutive winning days and reset after a gap;
// points accumulate all-time and rank the all-time leaderboard.
func TestStreakAndAllTime(cur realm, t *testing.T) {
	asOwner(cur)
	if got := SetDay(cross(cur), 2, 10); got != "day 2 started" {
		t.Fatalf("expected 'day 2 started', got %q", got)
	}
	testing.SetOriginCaller(testPlayerB)
	if got := Guess(cross(cur), 10); got != "correct! you won in 1 guesses (+100 points, streak 1)" {
		t.Fatalf("expected first-guess win, got %q", got)
	}

	asOwner(cur)
	if got := SetDay(cross(cur), 3, 20); got != "day 3 started" {
		t.Fatalf("expected 'day 3 started', got %q", got)
	}
	// Per-day counters reset on rollover.
	if TotalGuesses() != 0 || WinnersToday() != 0 {
		t.Fatalf("expected clean day, got total=%d winners=%d", TotalGuesses(), WinnersToday())
	}
	testing.SetOriginCaller(testPlayerB)
	if got := Guess(cross(cur), 15); got != "too low" {
		t.Fatalf("expected 'too low', got %q", got)
	}
	if got := Guess(cross(cur), 20); got != "correct! you won in 2 guesses (+95 points, streak 2)" {
		t.Fatalf("expected streak-2 win, got %q", got)
	}
	if ms := MyStats(cross(cur)); !strings.Contains(ms, "195 points") ||
		!strings.Contains(ms, "2 wins") || !strings.Contains(ms, "best 1") ||
		!strings.Contains(ms, "streak 2") {
		t.Fatalf("unexpected stats after day 3: %q", ms)
	}

	// Skip day 4: winning day 5 resets the streak to 1.
	asOwner(cur)
	if got := SetDay(cross(cur), 5, 30); got != "day 5 started" {
		t.Fatalf("expected 'day 5 started', got %q", got)
	}
	testing.SetOriginCaller(testPlayerB)
	if got := Guess(cross(cur), 30); got != "correct! you won in 1 guesses (+100 points, streak 1)" {
		t.Fatalf("expected streak-reset win, got %q", got)
	}
	if ms := MyStats(cross(cur)); !strings.Contains(ms, "295 points") ||
		!strings.Contains(ms, "3 wins") || !strings.Contains(ms, "streak 1") {
		t.Fatalf("unexpected stats after day 5: %q", ms)
	}
	if at := AllTimeLeaderboard(); !strings.Contains(at, "1. "+testPlayerB.String()) {
		t.Fatalf("expected player B ranked first all-time: %q", at)
	}
}

// SetDay guards: owner only, secret range, strictly increasing day.
func TestSetDayGuards(cur realm, t *testing.T) {
	asOwner(cur)
	if got := SetDay(cross(cur), 6, 55); got != "day 6 started" {
		t.Fatalf("expected 'day 6 started', got %q", got)
	}
	// Same or lower day cannot reset a live day.
	if got := SetDay(cross(cur), 6, 55); !strings.HasPrefix(got, "error: day must be greater") {
		t.Fatalf("expected day-increase error, got %q", got)
	}
	if got := SetDay(cross(cur), 4, 55); !strings.HasPrefix(got, "error: day must be greater") {
		t.Fatalf("expected day-increase error, got %q", got)
	}
	// Secret must be 1..100.
	if got := SetDay(cross(cur), 7, 0); got != "error: secret must be between 1 and 100" {
		t.Fatalf("expected secret range error, got %q", got)
	}
	if got := SetDay(cross(cur), 7, 101); got != "error: secret must be between 1 and 100" {
		t.Fatalf("expected secret range error, got %q", got)
	}
	// Non-owner cannot start a day.
	testing.SetOriginCaller(testPlayerA)
	if got := SetDay(cross(cur), 7, 55); got != "error: only the owner can start a new day" {
		t.Fatalf("expected owner error, got %q", got)
	}
	if Day() != 6 {
		t.Fatalf("failed SetDay calls must not move the day, got %d", Day())
	}
}

// The recent-guesses feed keeps only the last 10 events.
func TestRecentGuessesCap(cur realm, t *testing.T) {
	asOwner(cur)
	if got := SetDay(cross(cur), 10, 100); got != "day 10 started" {
		t.Fatalf("expected 'day 10 started', got %q", got)
	}
	testing.SetOriginCaller(testPlayerA)
	for n := 1; n <= 12; n++ {
		if got := Guess(cross(cur), n); got != "too low" {
			t.Fatalf("guess %d: expected 'too low', got %q", n, got)
		}
	}
	if TotalGuesses() != 12 || PlayersToday() != 1 {
		t.Fatalf("expected 12 total/1 player, got %d/%d", TotalGuesses(), PlayersToday())
	}
	rg := RecentGuesses()
	if strings.Contains(rg, "guessed 1 →") || strings.Contains(rg, "guessed 2 →") {
		t.Fatalf("recent feed should drop oldest entries: %q", rg)
	}
	if !strings.Contains(rg, "guessed 12 → too low") {
		t.Fatalf("recent feed missing newest entry: %q", rg)
	}
	if lines := strings.Count(strings.TrimSpace(rg), "\n") + 1; lines != 10 {
		t.Fatalf("expected 10 recent entries, got %d", lines)
	}
}
