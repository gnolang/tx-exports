package probe

import "testing"

func TestPing(cur realm, t *testing.T) {
	if got := Ping(cross(cur)); got != 1 {
		t.Fatalf("first Ping = %d, want 1", got)
	}
	if got := Render(""); got == "" {
		t.Fatal("empty Render")
	}
}
