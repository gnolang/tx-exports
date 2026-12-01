package guessdaily

import (
	"strings"
	"testing"
)

// Day 1 secret: init placeholder 42 (owner sets the real secret
// with SetDay). Day 2 secret in the reset test: 23, chosen by owner.

func TestDayOneFlow(cur realm, t *testing.T) {
	if Day() != 1 {
		t.Fatalf("expected day 1, got %d", Day())
	}
	if got := Guess(cross(cur), 50); got != "too high" {
		t.Fatalf("expected 'too high', got %q", got)
	}
	if got := Guess(cross(cur), 30); got != "too low" {
		t.Fatalf("expected 'too low', got %q", got)
	}
	if got := Guess(cross(cur), 42); got != "correct! you won in 3 guesses" {
		t.Fatalf("expected win message, got %q", got)
	}
	if Attempts(cross(cur)) != 3 {
		t.Fatalf("expected 3 attempts, got %d", Attempts(cross(cur)))
	}
	if got := Guess(cross(cur), 62); got != "you already won today" {
		t.Fatalf("expected 'you already won today', got %q", got)
	}
	if TotalGuesses() != 3 {
		t.Fatalf("expected 3 total guesses, got %d", TotalGuesses())
	}
	if lb := Leaderboard(); !strings.Contains(lb, "3 guesses") {
		t.Fatalf("leaderboard missing winner: %q", lb)
	}
}

func TestSetDayResets(cur realm, t *testing.T) {
	// In tests, init runs without a user caller, so owner is empty.
	// Simulate the on-chain deploy by adopting the test caller as owner.
	owner = address(WhoAmI(cross(cur)))
	// A non-owner cannot start a new day.
	testing.SetOriginCaller(address("g1skl80cuz8zq3lul9pgz5pc35l2pfzgxgfpsqkx"))
	if got := SetDay(cross(cur), 2, 23); got != "error: only the owner can start a new day" {
		t.Fatalf("expected owner error, got %q", got)
	}
	// The owner can, but the secret must be 1..100.
	testing.SetOriginCaller(Owner())
	if got := SetDay(cross(cur), 2, 0); got != "error: secret must be between 1 and 100" {
		t.Fatalf("expected secret range error, got %q", got)
	}
	if got := SetDay(cross(cur), 2, 23); got != "day 2 started" {
		t.Fatalf("expected 'day 2 started', got %q", got)
	}
	if Day() != 2 {
		t.Fatalf("expected day 2, got %d", Day())
	}
	if Attempts(cross(cur)) != 0 {
		t.Fatalf("expected 0 attempts after reset, got %d", Attempts(cross(cur)))
	}
	if got := Guess(cross(cur), 23); got != "correct! you won in 1 guesses" {
		t.Fatalf("expected win message, got %q", got)
	}
}

func TestGuessOutOfRange(cur realm, t *testing.T) {
	if got := Guess(cross(cur), 0); got != "error: guess a number between 1 and 100" {
		t.Fatalf("expected range error, got %q", got)
	}
	if got := Guess(cross(cur), 101); got != "error: guess a number between 1 and 100" {
		t.Fatalf("expected range error, got %q", got)
	}
}
