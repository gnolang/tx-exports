package m0probe

import "testing"

func TestBump(cur realm, t *testing.T) {
	bumps = 0
	if got := Bump(cross(cur)); got != 1 {
		t.Fatalf("Bump() = %d, want 1", got)
	}
	if got := Render(""); got != "# m0probe\n\nbumps: 1\n" {
		t.Fatalf("Render() = %q", got)
	}
}
