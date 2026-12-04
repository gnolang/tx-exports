package demo

import "testing"

func TestIncrement(cur realm, t *testing.T) {
	before := Value()
	Increment(cross(cur))
	if Value() != before+1 {
		t.Fatalf("expected %d, got %d", before+1, Value())
	}
}

func TestReset(cur realm, t *testing.T) {
	Increment(cross(cur))
	Reset(cross(cur))
	if Value() != 0 {
		t.Fatalf("expected 0 after Reset, got %d", Value())
	}
}
