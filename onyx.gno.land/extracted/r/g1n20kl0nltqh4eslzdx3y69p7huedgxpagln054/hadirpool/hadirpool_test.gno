package hadirpool

import "testing"

// Pure-logic tests: these need no chain context, so they run anywhere
// `gno test` runs. The full state machine (RSVP -> check-in -> settle,
// refunds, dust, capacity) is exercised by the Go mirror in ../mirror,
// which implements the identical rules with explicit balances.

func TestSplitPoolEven(cur realm, t *testing.T) {
	share, dust := splitPool(3000000, 3)
	if share != 1000000 || dust != 0 {
		t.Fatalf("expected 1000000/0, got %d/%d", share, dust)
	}
}

func TestSplitPoolDust(cur realm, t *testing.T) {
	share, dust := splitPool(1000000, 3)
	if share != 333333 || dust != 1 {
		t.Fatalf("expected 333333/1, got %d/%d", share, dust)
	}
	if share*3+dust != 1000000 {
		t.Fatalf("split must conserve the pool")
	}
}

func TestSplitPoolNobodyCheckedIn(cur realm, t *testing.T) {
	share, dust := splitPool(5000000, 0)
	if share != 0 || dust != 5000000 {
		t.Fatalf("expected 0/5000000, got %d/%d", share, dust)
	}
}

func TestSplitPoolNoNoShows(cur realm, t *testing.T) {
	share, dust := splitPool(0, 5)
	if share != 0 || dust != 0 {
		t.Fatalf("expected 0/0, got %d/%d", share, dust)
	}
}

func TestCleanStripsMarkdown(cur realm, t *testing.T) {
	if got := clean("  a|b<c>`d`  ", 80); got != "a b c  d" {
		t.Fatalf("unexpected clean result %q", got)
	}
	if got := clean("hello world this is long", 5); got != "hello" {
		t.Fatalf("expected truncation to hello, got %q", got)
	}
}

func TestValidCreate(cur realm, t *testing.T) {
	if msg := validCreate("Meetup", 1000000, 50, 1000, 1000); msg != "" {
		t.Fatalf("valid input rejected: %s", msg)
	}
	if validCreate("", 1000000, 50, 1000, 1000) == "" {
		t.Fatalf("empty title accepted")
	}
	if validCreate("x", 1, 50, 1000, 1000) == "" {
		t.Fatalf("tiny deposit accepted")
	}
	if validCreate("x", 1000000, 0, 1000, 1000) == "" {
		t.Fatalf("zero capacity accepted")
	}
	if validCreate("x", 1000000, 50, 0, 1000) == "" {
		t.Fatalf("zero rsvp window accepted")
	}
}
