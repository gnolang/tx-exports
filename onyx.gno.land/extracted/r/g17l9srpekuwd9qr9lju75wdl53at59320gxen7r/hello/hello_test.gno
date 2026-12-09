package hello

import "testing"

func TestIncrement(cur realm, t *testing.T) {
	count = 0
	if got := Increment(cross(cur)); got != 1 {
		t.Fatalf("Increment() = %d, want 1", got)
	}
	if got := Increment(cross(cur)); got != 2 {
		t.Fatalf("Increment() = %d, want 2", got)
	}
}

func TestRender(t *testing.T) {
	res := Render("")
	if res != "hello, gnome tavern!" {
		t.Fatalf("Render() = %q, want %q", res, "hello, gnome tavern!")
	}
}
