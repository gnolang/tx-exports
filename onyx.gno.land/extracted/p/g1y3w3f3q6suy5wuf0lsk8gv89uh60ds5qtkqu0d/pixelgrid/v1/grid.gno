package pixelgrid

import "strconv"

// MaxSide bounds the width and height of a Grid. It keeps worst-case render
// cost predictable for queries.
const MaxSide = 256

// tile is a square block of the canvas. Each tile is a distinct object, so
// changing one pixel only re-persists tileSize² bytes.
type tile struct {
	px []byte
}

// Grid is a width×height canvas of palette indexes (0 = unpainted).
type Grid struct {
	width, height  int
	tileSize       int
	tilesX, tilesY int
	tiles          []*tile
	painted        int // number of non-zero pixels
}

// NewGrid creates an empty grid. width and height must be positive multiples
// of tileSize, and no larger than MaxSide.
func NewGrid(width, height, tileSize int) *Grid {
	if tileSize <= 0 {
		panic("pixelgrid: tileSize must be positive")
	}
	if width <= 0 || height <= 0 || width > MaxSide || height > MaxSide {
		panic("pixelgrid: width and height must be in 1.." + strconv.Itoa(MaxSide))
	}
	if width%tileSize != 0 || height%tileSize != 0 {
		panic("pixelgrid: width and height must be multiples of tileSize")
	}
	g := &Grid{
		width:    width,
		height:   height,
		tileSize: tileSize,
		tilesX:   width / tileSize,
		tilesY:   height / tileSize,
	}
	g.tiles = make([]*tile, g.tilesX*g.tilesY)
	for i := range g.tiles {
		g.tiles[i] = &tile{px: make([]byte, tileSize*tileSize)}
	}
	return g
}

// Width returns the grid width in pixels.
func (g *Grid) Width() int { return g.width }

// Height returns the grid height in pixels.
func (g *Grid) Height() int { return g.height }

// TileSize returns the side of one tile in pixels.
func (g *Grid) TileSize() int { return g.tileSize }

// TilesX returns the number of tile columns.
func (g *Grid) TilesX() int { return g.tilesX }

// TilesY returns the number of tile rows.
func (g *Grid) TilesY() int { return g.tilesY }

// Painted returns the number of non-background pixels.
func (g *Grid) Painted() int { return g.painted }

// InBounds reports whether (x, y) is inside the grid.
func (g *Grid) InBounds(x, y int) bool {
	return x >= 0 && y >= 0 && x < g.width && y < g.height
}

// TileOf returns the tile coordinates containing pixel (x, y).
func (g *Grid) TileOf(x, y int) (int, int) {
	return x / g.tileSize, y / g.tileSize
}

// ValidTile reports whether (tx, ty) are valid tile coordinates.
func (g *Grid) ValidTile(tx, ty int) bool {
	return tx >= 0 && ty >= 0 && tx < g.tilesX && ty < g.tilesY
}

func (g *Grid) locate(x, y int) (*tile, int) {
	if !g.InBounds(x, y) {
		panic("pixelgrid: pixel (" + strconv.Itoa(x) + "," + strconv.Itoa(y) + ") out of bounds")
	}
	tx, ty := x/g.tileSize, y/g.tileSize
	t := g.tiles[ty*g.tilesX+tx]
	return t, (y%g.tileSize)*g.tileSize + (x % g.tileSize)
}

// Get returns the palette index at (x, y). It panics when out of bounds.
func (g *Grid) Get(x, y int) int {
	t, i := g.locate(x, y)
	return int(t.px[i])
}

// Set paints (x, y) with color c and returns the previous color.
// c must be in 0..255; palette validation is the caller's responsibility.
func (g *Grid) Set(x, y, c int) int {
	if c < 0 || c > 255 {
		panic("pixelgrid: color out of byte range")
	}
	t, i := g.locate(x, y)
	prev := int(t.px[i])
	if prev == c {
		return prev
	}
	switch {
	case prev == 0:
		g.painted++
	case c == 0:
		g.painted--
	}
	t.px[i] = byte(c)
	return prev
}

// TilePainted returns the number of non-background pixels in tile (tx, ty).
func (g *Grid) TilePainted(tx, ty int) int {
	if !g.ValidTile(tx, ty) {
		panic("pixelgrid: tile out of bounds")
	}
	n := 0
	for _, b := range g.tiles[ty*g.tilesX+tx].px {
		if b != 0 {
			n++
		}
	}
	return n
}

// Clone returns a deep copy of the grid, e.g. to archive a finished season.
func (g *Grid) Clone() *Grid {
	c := &Grid{
		width:    g.width,
		height:   g.height,
		tileSize: g.tileSize,
		tilesX:   g.tilesX,
		tilesY:   g.tilesY,
		painted:  g.painted,
	}
	c.tiles = make([]*tile, len(g.tiles))
	for i, t := range g.tiles {
		px := make([]byte, len(t.px))
		copy(px, t.px)
		c.tiles[i] = &tile{px: px}
	}
	return c
}

// Clear resets every pixel to the background color. Only tiles that contain
// paint are rewritten.
func (g *Grid) Clear() {
	for _, t := range g.tiles {
		dirty := false
		for _, b := range t.px {
			if b != 0 {
				dirty = true
				break
			}
		}
		if dirty {
			t.px = make([]byte, g.tileSize*g.tileSize)
		}
	}
	g.painted = 0
}
