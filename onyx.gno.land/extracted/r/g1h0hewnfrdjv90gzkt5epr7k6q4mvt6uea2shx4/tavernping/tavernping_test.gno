package tavernping

import "testing"

func TestPing(t *testing.T) {
	if got := Ping(); got != "pong" {
		t.Fatalf("Ping() = %q, want %q", got, "pong")
	}
	if got := Count(); got != 1 {
		t.Fatalf("Count() = %d, want 1", got)
	}
	Ping()
	if got := Count(); got != 2 {
		t.Fatalf("Count() = %d, want 2", got)
	}
}

func TestRender(t *testing.T) {
	got := Render("")
	if got == "" {
		t.Fatal("Render() returned empty string")
	}
}
