package pixelgrid

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestNewGridDimensions(t *testing.T) {
	g := NewGrid(32, 16, 8)
	uassert.Equal(t, 32, g.Width())
	uassert.Equal(t, 16, g.Height())
	uassert.Equal(t, 8, g.TileSize())
	uassert.Equal(t, 4, g.TilesX())
	uassert.Equal(t, 2, g.TilesY())
	uassert.Equal(t, 0, g.Painted())
}

func TestNewGridRejectsBadShapes(cur realm, t *testing.T) {
	uassert.PanicsWithMessage(t, cur, "pixelgrid: tileSize must be positive", func() { NewGrid(8, 8, 0) })
	uassert.PanicsWithMessage(t, cur, "pixelgrid: width and height must be in 1..256", func() { NewGrid(0, 8, 4) })
	uassert.PanicsWithMessage(t, cur, "pixelgrid: width and height must be in 1..256", func() { NewGrid(512, 8, 4) })
	uassert.PanicsWithMessage(t, cur, "pixelgrid: width and height must be multiples of tileSize", func() { NewGrid(10, 8, 4) })
}

func TestSetGetAndPaintedCounter(t *testing.T) {
	g := NewGrid(16, 16, 8)
	uassert.Equal(t, 0, g.Set(3, 4, 2))
	uassert.Equal(t, 2, g.Get(3, 4))
	uassert.Equal(t, 1, g.Painted())

	// Repaint with another color: counter unchanged, previous color returned.
	uassert.Equal(t, 2, g.Set(3, 4, 5))
	uassert.Equal(t, 1, g.Painted())

	// Same color is a no-op.
	uassert.Equal(t, 5, g.Set(3, 4, 5))
	uassert.Equal(t, 1, g.Painted())

	// Erasing (color 0) decrements.
	uassert.Equal(t, 5, g.Set(3, 4, 0))
	uassert.Equal(t, 0, g.Painted())
}

func TestPixelsLandInTheRightTile(t *testing.T) {
	g := NewGrid(16, 16, 8)
	g.Set(0, 0, 1)
	g.Set(15, 15, 1)
	g.Set(9, 2, 1)
	uassert.Equal(t, 1, g.TilePainted(0, 0))
	uassert.Equal(t, 1, g.TilePainted(1, 0))
	uassert.Equal(t, 0, g.TilePainted(0, 1))
	uassert.Equal(t, 1, g.TilePainted(1, 1))
	tx, ty := g.TileOf(9, 2)
	uassert.Equal(t, 1, tx)
	uassert.Equal(t, 0, ty)
	// Neighbours of a painted pixel stay untouched.
	uassert.Equal(t, 0, g.Get(8, 2))
	uassert.Equal(t, 0, g.Get(10, 2))
	uassert.Equal(t, 0, g.Get(9, 1))
}

func TestBoundsChecks(cur realm, t *testing.T) {
	g := NewGrid(8, 8, 4)
	uassert.True(t, g.InBounds(7, 7))
	uassert.False(t, g.InBounds(8, 0))
	uassert.False(t, g.InBounds(-1, 0))
	uassert.True(t, g.ValidTile(1, 1))
	uassert.False(t, g.ValidTile(2, 0))
	uassert.PanicsWithMessage(t, cur, "pixelgrid: pixel (8,0) out of bounds", func() { g.Get(8, 0) })
	uassert.PanicsWithMessage(t, cur, "pixelgrid: pixel (0,-1) out of bounds", func() { g.Set(0, -1, 1) })
	uassert.PanicsWithMessage(t, cur, "pixelgrid: color out of byte range", func() { g.Set(0, 0, 256) })
	uassert.PanicsWithMessage(t, cur, "pixelgrid: tile out of bounds", func() { g.TilePainted(5, 5) })
}

func TestCloneIsDeep(t *testing.T) {
	g := NewGrid(8, 8, 4)
	g.Set(1, 1, 3)
	c := g.Clone()
	g.Set(1, 1, 4)
	g.Set(2, 2, 4)
	uassert.Equal(t, 3, c.Get(1, 1))
	uassert.Equal(t, 0, c.Get(2, 2))
	uassert.Equal(t, 1, c.Painted())
	uassert.Equal(t, 2, g.Painted())
}

func TestClear(t *testing.T) {
	g := NewGrid(8, 8, 4)
	g.Set(1, 1, 3)
	g.Set(7, 7, 2)
	g.Clear()
	uassert.Equal(t, 0, g.Painted())
	uassert.Equal(t, 0, g.Get(1, 1))
	uassert.Equal(t, 0, g.Get(7, 7))
}

func TestPalette(cur realm, t *testing.T) {
	uassert.Equal(t, 9, Chalk.Len())
	uassert.True(t, Chalk.Valid(0))
	uassert.True(t, Chalk.Valid(8))
	uassert.False(t, Chalk.Valid(9))
	uassert.False(t, Chalk.Valid(-1))
	uassert.Equal(t, "🟥", Chalk.At(2).Emoji)
	uassert.Equal(t, "Slate", Chalk.At(42).Name)
	uassert.PanicsWithMessage(t, cur, "invalid color 9: palette has colors 0..8", func() { Chalk.MustValid(9) })
}
