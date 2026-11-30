package hello

import "testing"

func TestIncrement(t *testing.T) {
	if GetCount() != 0 {
		t.Fatalf("expected count 0, got %d", GetCount())
	}
	Increment()
	Increment()
	if GetCount() != 2 {
		t.Fatalf("expected count 2, got %d", GetCount())
	}
}
