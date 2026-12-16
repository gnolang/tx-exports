package floorkit

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestSeedDeterministic(t *testing.T) {
	a, b := SeedFrom("x"), SeedFrom("x")
	for i := 0; i < 80; i++ { // crosses the 32-byte rehash boundary twice
		uassert.Equal(t, a.Byte(), b.Byte())
	}
}

func TestSeedDiffersPerHeroAndFloor(t *testing.T) {
	first := func(hero, floor string) string {
		s := NewSeed(hero, floor)
		return s.Name() + s.Name() + s.Name()
	}
	base := first("g1a", "f1")
	uassert.Equal(t, base, first("g1a", "f1"))
	uassert.NotEqual(t, base, first("g1b", "f1"))
	uassert.NotEqual(t, base, first("g1a", "f2"))
}

func TestIntnBounds(cur realm, t *testing.T) {
	s := SeedFrom("bounds")
	for i := 0; i < 100; i++ {
		n := s.Intn(7)
		uassert.True(t, n >= 0 && n < 7)
	}
	uassert.PanicsWithMessage(t, cur, "Intn: n must be in [1, 256]", func() { s.Intn(0) })
}

func TestBadgePaletteHasNoTransparentChar(t *testing.T) {
	_, ok := BadgePalette['.']
	uassert.False(t, ok) // '.' is the conventional transparent pixel
}
