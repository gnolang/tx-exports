package hello

import "testing"

// TestBump verifies the counter increments and returns the new value.
func TestBump(cur realm, t *testing.T) {
	bumps = 0
	if got := Bump(cur); got != 1 {
		t.Fatalf("Bump() first call = %d, want 1", got)
	}
	if got := Bump(cur); got != 2 {
		t.Fatalf("Bump() second call = %d, want 2", got)
	}
}

// TestGreeting verifies the stored greeting string.
func TestGreeting(cur realm, t *testing.T) {
	if got := Greeting(cur); got != "Hello, Gnome Tavern!" {
		t.Fatalf("Greeting() = %q, want %q", got, "Hello, Gnome Tavern!")
	}
}

// TestRender verifies the gnoweb render output.
func TestRender(t *testing.T) {
	bumps = 3
	if got := Render(""); got != "Hello, Gnome Tavern! Bumps: 3" {
		t.Fatalf("Render() = %q, want %q", got, "Hello, Gnome Tavern! Bumps: 3")
	}
}
