package curve_v2

import "testing"

// lcg is a tiny deterministic generator so property tests need no imports and
// behave the same on every run.
type lcg struct{ s uint64 }

func (g *lcg) next() uint64 {
	g.s = g.s*6364136223846793005 + 1442695040888963407
	return g.s >> 11
}

// between returns a value in [lo, hi].
func (g *lcg) between(lo, hi uint64) uint64 {
	return lo + g.next()%(hi-lo+1)
}

func newDefault(t *testing.T) *Curve {
	t.Helper()
	c, err := NewCurve(DefaultParams())
	if err != nil {
		t.Fatalf("NewCurve: %v", err)
	}
	return c
}

// ge128 reports whether (ah:al) >= (bh:bl).
func ge128(ah, al, bh, bl uint64) bool {
	if ah != bh {
		return ah > bh
	}
	return al >= bl
}
