package hello

import "testing"

func TestIncrement(cur realm, t *testing.T) {
	val := Increment(cross(cur))
	if val != 1 {
		t.Fatalf("expected 1, got %d", val)
	}
	val = Increment(cross(cur))
	if val != 2 {
		t.Fatalf("expected 2, got %d", val)
	}
	if got := Count(); got != 2 {
		t.Fatalf("expected Count() 2, got %d", got)
	}
}

func TestRender(cur realm, t *testing.T) {
	out := Render("")
	if out == "" {
		t.Fatalf("Render returned empty string")
	}
}
