package counter

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestIncrement(cur realm, t *testing.T) {
	count = 0
	if got := Increment(cross(cur)); got != 1 {
		t.Fatalf("Increment() = %d, want 1", got)
	}
	if got := Increment(cross(cur)); got != 2 {
		t.Fatalf("Increment() = %d, want 2", got)
	}
	if Value() != 2 {
		t.Fatalf("Value() = %d, want 2", Value())
	}
}

func TestDecrement(cur realm, t *testing.T) {
	count = 1
	if got := Decrement(cross(cur)); got != 0 {
		t.Fatalf("Decrement() = %d, want 0", got)
	}
}

func TestDecrementBelowZeroAborts(cur realm, t *testing.T) {
	count = 0
	// A panic inside a crossing call aborts the whole call across the realm
	// boundary; it cannot be recovered, so assert the abort instead.
	uassert.AbortsWithMessage(t, cur, "counter cannot go below zero", func() {
		Decrement(cross(cur))
	})
}

func TestRender(t *testing.T) {
	count = 42
	out := Render("")
	if !strings.Contains(out, "**42**") {
		t.Fatalf("Render() = %q, want it to contain the value", out)
	}
}
