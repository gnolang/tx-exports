package rng

import "testing"

// The first rolls of seed 1, from the browser's generator (seeded.ts).
func TestKnownRolls(t *testing.T) {
	r := New(1)
	want := []uint32{2693262067, 11749833, 2265367787}
	for i, w := range want {
		if got := r.Next(); got != w {
			t.Fatalf("roll %d: got %d, want %d", i, got, w)
		}
	}
}

func TestInt(t *testing.T) {
	r := New(42)
	for i := 0; i < 1000; i++ {
		if v := r.Int(6); v >= 6 {
			t.Fatalf("Int(6) gave %d", v)
		}
	}
}
