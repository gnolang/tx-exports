package pixelgrid

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestStampsRecordAndGet(t *testing.T) {
	s := NewStamps(32, 32, 16)
	_, _, _, ok := s.Get(5, 5)
	uassert.False(t, ok, "fresh pixel has no stamp")

	s.Record(5, 5, 7, 1700000000)
	id, unix, count, ok := s.Get(5, 5)
	uassert.True(t, ok)
	uassert.Equal(t, uint32(7), id)
	uassert.Equal(t, int64(1700000000), unix)
	uassert.Equal(t, 1, count)

	s.Record(5, 5, 4000000000, 1700000100) // large ids round-trip
	id, unix, count, _ = s.Get(5, 5)
	uassert.Equal(t, uint32(4000000000), id)
	uassert.Equal(t, int64(1700000100), unix)
	uassert.Equal(t, 2, count)

	// Neighbours and other tiles are untouched.
	_, _, _, ok = s.Get(6, 5)
	uassert.False(t, ok)
	_, _, _, ok = s.Get(20, 20)
	uassert.False(t, ok)
}

func TestStampsAreLazyPerTile(t *testing.T) {
	s := NewStamps(32, 32, 16)
	s.Record(31, 31, 1, 1)
	uassert.True(t, s.tiles[3] != nil)
	uassert.True(t, s.tiles[0] == nil && s.tiles[1] == nil && s.tiles[2] == nil)
	uassert.Equal(t, 16*16*stampSize, len(s.tiles[3].b))
}

func TestStampsCountSaturates(t *testing.T) {
	s := NewStamps(16, 16, 16)
	ti, off := s.locate(0, 0)
	s.Record(0, 0, 1, 1)
	s.tiles[ti].b[off+8], s.tiles[ti].b[off+9] = 0xff, 0xfe
	s.Record(0, 0, 1, 1)
	s.Record(0, 0, 1, 1)
	_, _, count, _ := s.Get(0, 0)
	uassert.Equal(t, 65535, count)
}

func TestStampsResetAndBounds(cur realm, t *testing.T) {
	s := NewStamps(16, 16, 8)
	s.Record(1, 1, 1, 1)
	s.Reset()
	_, _, _, ok := s.Get(1, 1)
	uassert.False(t, ok)
	uassert.PanicsWithMessage(t, cur, "pixelgrid: pixel (16,0) out of bounds", func() { s.Record(16, 0, 1, 1) })
	uassert.PanicsWithMessage(t, cur, "pixelgrid: width and height must be multiples of tileSize", func() { NewStamps(10, 10, 4) })
}
