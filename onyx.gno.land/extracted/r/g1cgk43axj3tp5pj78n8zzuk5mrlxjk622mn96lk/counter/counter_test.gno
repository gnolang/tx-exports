package counter

import "testing"

func TestIncrement(cur realm, t *testing.T) {
	if got := Increment(cross(cur)); got != 1 {
		t.Fatalf("first increment: got %d, want 1", got)
	}
	if got := Increment(cross(cur)); got != 2 {
		t.Fatalf("second increment: got %d, want 2", got)
	}
	if got := Render(""); got != "Count: 2" {
		t.Fatalf("render after increments: got %q, want Count: 2", got)
	}
}
