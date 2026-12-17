package counter

import "testing"

func TestIncrement(cur realm, t *testing.T) {
	if v := Increment(cross(cur)); v != 1 {
		t.Fatalf("expected 1, got %d", v)
	}
}
