package hello

import (
	"strings"
	"testing"
)

func TestWave(cur realm, t *testing.T) {
	visits = 0 // reset state so tests don't depend on each other
	if got := Wave(cross(cur)); got != 1 {
		t.Fatalf("expected 1 wave, got %d", got)
	}
	if got := Wave(cross(cur)); got != 2 {
		t.Fatalf("expected 2 waves, got %d", got)
	}
}

func TestRender(t *testing.T) {
	visits = 0
	page := Render("")
	if !strings.Contains(page, "Waves so far: **0**") {
		t.Fatalf("unexpected page:\n%s", page)
	}
}
