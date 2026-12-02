package brawl

import "testing"

func TestProfileRoundTrip(t *testing.T) {
	for _, s := range []string{"c1t3i1f6j8r6a7b2s5d4k0", "c0t3i0f9j9r8a9b9s9d9k5", "c4t9i9f0j0r1a0b0s0d0k0"} {
		if got := MustProfile(s).String(); got != s {
			t.Errorf("%s came back as %s", s, got)
		}
	}
}

func TestProfileRefused(t *testing.T) {
	for _, s := range []string{"", "c5t3i1f6j8r6a7b2s5d4k0", "c1t1i1f6j8r6a7b2s5d4k0", "c1t2i1f6j8r6a7b2s5d4k0", "c1t3i1f6j8r9a7b2s5d4k0", "c1t3i1f6j8r6a7b2s5d4k6", "t3c1i1f6j8r6a7b2s5d4k0"} {
		if _, err := ParseProfile(s); err == nil {
			t.Errorf("%q should be refused", s)
		}
	}
}

// the busiest profile allowed: re-plans every 2 ticks, looks 8 squares out
func TestGasVersusProfileBusy(t *testing.T) {
	VersusProfile(3, Hunter, "c0t3i0f9j9r8a9b9s9d9k5", gen(77))
}
func TestGasVersusProfileCollector(t *testing.T) {
	VersusProfile(3, Hunter, "c4t3i0f0j9r8a0b0s9d0k0", gen(77))
}
func TestGasVersusProfileTypical(t *testing.T) {
	VersusProfile(3, Hunter, "c1t3i1f6j8r6a7b2s5d4k0", gen(77))
}

// a profile bot saved and restored every 37 ticks plays the same match
func TestProfileSnapshot(t *testing.T) {
	p := MustProfile("c2t4i2f1j5r4a3b6s9d8k3")
	inA := gen(91)
	a, b := VersusProfile(12, Brawler, p.String(), inA)
	g := New(12, Brawler, p.Class)
	var bot Actor = NewProfileBot(p, 12)
	for i := 0; i < Ticks; i++ {
		if i%37 == 0 {
			bot = RestoreActor(bot.Snapshot())
			g = Restore(g.Snapshot())
		}
		m0, a0 := in(inA, i)
		m1, a1 := bot.Act(g, 1)
		g.Step(m0, a0, m1, a1)
	}
	if g.F[0].Gold != a || g.F[1].Gold != b {
		t.Errorf("restored match %d-%d, straight match %d-%d", g.F[0].Gold, g.F[1].Gold, a, b)
	}
}
