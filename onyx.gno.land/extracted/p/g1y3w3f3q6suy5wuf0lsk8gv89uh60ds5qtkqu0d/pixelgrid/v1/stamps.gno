package pixelgrid

import "strconv"

// stampSize is the number of bytes stored per pixel:
// 4 bytes owner id, 4 bytes unix seconds, 2 bytes paint count.
const stampSize = 10

// Stamps records, for every pixel of a canvas, who painted it last (a
// caller-assigned uint32 id), when (unix seconds) and how many times.
//
// Storage is one []byte per tile, allocated on the tile's first stamp. After
// that, recording a stamp rewrites bytes in place and never grows state, so
// a realm pays the storage deposit for a tile's provenance exactly once
// instead of allocating a tree node per pixel.
type Stamps struct {
	width, height, tileSize, tilesX int
	tiles                           []*stampTile
}

type stampTile struct {
	b []byte
}

// NewStamps creates an empty stamp layer with the same geometry rules as
// NewGrid.
func NewStamps(width, height, tileSize int) *Stamps {
	g := NewGrid(width, height, tileSize) // validates geometry
	return &Stamps{
		width:    width,
		height:   height,
		tileSize: tileSize,
		tilesX:   g.tilesX,
		tiles:    make([]*stampTile, g.tilesX*g.tilesY),
	}
}

func (s *Stamps) locate(x, y int) (int, int) {
	if x < 0 || y < 0 || x >= s.width || y >= s.height {
		panic("pixelgrid: pixel (" + strconv.Itoa(x) + "," + strconv.Itoa(y) + ") out of bounds")
	}
	ti := (y/s.tileSize)*s.tilesX + x/s.tileSize
	off := ((y%s.tileSize)*s.tileSize + x%s.tileSize) * stampSize
	return ti, off
}

// Record stamps pixel (x, y) with owner id and a unix timestamp, and
// increments its paint count (saturating at 65535).
func (s *Stamps) Record(x, y int, id uint32, unix int64) {
	ti, off := s.locate(x, y)
	t := s.tiles[ti]
	if t == nil {
		t = &stampTile{b: make([]byte, s.tileSize*s.tileSize*stampSize)}
		s.tiles[ti] = t
	}
	if unix < 0 {
		unix = 0
	}
	b := t.b
	putUint32(b[off:], id)
	putUint32(b[off+4:], uint32(unix))
	count := int(b[off+8])<<8 | int(b[off+9])
	if count < 65535 {
		count++
	}
	b[off+8] = byte(count >> 8)
	b[off+9] = byte(count)
}

// Get returns the stamp of pixel (x, y). ok is false if it was never stamped.
func (s *Stamps) Get(x, y int) (id uint32, unix int64, count int, ok bool) {
	ti, off := s.locate(x, y)
	t := s.tiles[ti]
	if t == nil {
		return 0, 0, 0, false
	}
	b := t.b
	count = int(b[off+8])<<8 | int(b[off+9])
	if count == 0 {
		return 0, 0, 0, false
	}
	return getUint32(b[off:]), int64(getUint32(b[off+4:])), count, true
}

// Reset forgets every stamp (e.g. when a new season starts).
func (s *Stamps) Reset() {
	for i := range s.tiles {
		s.tiles[i] = nil
	}
}

func putUint32(b []byte, v uint32) {
	b[0] = byte(v >> 24)
	b[1] = byte(v >> 16)
	b[2] = byte(v >> 8)
	b[3] = byte(v)
}

func getUint32(b []byte) uint32 {
	return uint32(b[0])<<24 | uint32(b[1])<<16 | uint32(b[2])<<8 | uint32(b[3])
}
