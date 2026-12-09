// Package pixelcommons is a shared 32x32 pixel mural that lives entirely in
// chain state and renders as an SVG straight inside gnoweb.
//
// Every address has an ink well: 128 drops that refill by one drop per
// block. Painting a pixel costs one drop, so no single wallet can flood the
// wall, and coordinated groups beat lone vandals. The realm remembers who
// last painted each pixel (territory), keeps a lifetime stroke count, and
// takes a snapshot every 50 strokes for a time-lapse.
package pixelcommons

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	Size          = 32
	MaxInk        = int64(128)
	MaxRun        = 32 // pixels per PaintRow call
	SnapshotEvery = 50 // strokes between time-lapse frames
	MaxSnapshots  = 24
	DefaultColor  = byte(1)
)

// Palette is the PICO-8 16-color palette.
var Palette = [16]string{
	"#000000", "#1d2b53", "#7e2553", "#008751",
	"#ab5236", "#5f574f", "#c2c3c7", "#fff1e8",
	"#ff004d", "#ffa300", "#ffec27", "#00e436",
	"#29adff", "#83769c", "#ff77a8", "#ffccaa",
}

var ColorNames = [16]string{
	"black", "navy", "plum", "green", "brown", "slate", "silver", "cream",
	"red", "orange", "yellow", "lime", "sky", "lavender", "pink", "peach",
}

type Painter struct {
	Addr     address
	Index    int
	Strokes  int   // lifetime pixels painted
	Owned    int   // pixels currently showing this painter's paint
	ink      int64 // drops at lastSeen
	lastSeen int64
}

type Stroke struct {
	Painter address
	X, Y    int
	N       int
	Color   byte
	Height  int64
}

var (
	canvas    []byte   // Size*Size palette indexes
	owner     []int    // painter index per pixel, -1 = untouched
	painters  = avl.NewTree() // address -> *Painter
	byIndex   []*Painter
	strokes   int
	recent    []Stroke
	snapshots []string // hex-encoded canvases (one char per pixel)
	snapAt    []int64
)

func init() {
	canvas = make([]byte, Size*Size)
	owner = make([]int, Size*Size)
	for i := range canvas {
		canvas[i] = DefaultColor
		owner[i] = -1
	}
}

// Paint colors a single pixel. color is a palette index 0-15.
func Paint(cur realm, x, y, color int) {
	if color < 0 || color > 15 {
		panic("color must be a palette index 0-15")
	}
	paintRun(cur.Previous().Address(), x, y, []byte{byte(color)})
}

// PaintRow paints consecutive pixels to the right of (x, y). colors is a
// string of hex digits, one per pixel ("0"-"f"); "." leaves a pixel as is.
// Example: PaintRow(4, 10, "88.88") paints red-red-skip-red-red.
func PaintRow(cur realm, x, y int, colors string) {
	if len(colors) == 0 || len(colors) > MaxRun {
		panic("colors must be 1 to " + strconv.Itoa(MaxRun) + " characters")
	}
	run := make([]byte, len(colors))
	for i := 0; i < len(colors); i++ {
		c := colors[i]
		switch {
		case c >= '0' && c <= '9':
			run[i] = c - '0'
		case c >= 'a' && c <= 'f':
			run[i] = c - 'a' + 10
		case c >= 'A' && c <= 'F':
			run[i] = c - 'A' + 10
		case c == '.':
			run[i] = 255
		default:
			panic("colors must be hex digits 0-f or '.'")
		}
	}
	paintRun(cur.Previous().Address(), x, y, run)
}

func paintRun(who address, x, y int, run []byte) {
	if x < 0 || y < 0 || x >= Size || y >= Size {
		panic("pixel out of bounds: the wall is 32x32, coordinates 0-31")
	}
	if x+len(run) > Size {
		panic("row runs off the right edge of the wall")
	}
	cost := int64(0)
	for _, c := range run {
		if c != 255 {
			cost++
		}
	}
	if cost == 0 {
		panic("nothing to paint")
	}
	h := runtime.ChainHeight()
	p := getPainter(who)
	ink := inkAt(p, h)
	if ink < cost {
		panic("not enough ink: have " + strconv.FormatInt(ink, 10) + ", need " + strconv.FormatInt(cost, 10) + "; it refills 1 drop per block")
	}
	p.ink = ink - cost
	p.lastSeen = h

	for i, c := range run {
		if c == 255 {
			continue
		}
		idx := y*Size + x + i
		if prev := owner[idx]; prev >= 0 {
			byIndex[prev].Owned--
		}
		canvas[idx] = c
		owner[idx] = p.Index
		p.Owned++
		p.Strokes++
		strokes++
		if strokes%SnapshotEvery == 0 {
			takeSnapshot(h)
		}
	}
	first := run[0]
	for _, c := range run {
		if c != 255 {
			first = c
			break
		}
	}
	recent = append(recent, Stroke{Painter: who, X: x, Y: y, N: int(cost), Color: first, Height: h})
	if len(recent) > 10 {
		recent = recent[len(recent)-10:]
	}
	chain.Emit("Paint", "painter", who.String(), "x", strconv.Itoa(x), "y", strconv.Itoa(y), "pixels", strconv.FormatInt(cost, 10))
}

// Ink returns how many drops an address can spend right now.
func Ink(a address) int64 {
	v := painters.Get(a.String())
	if v == nil {
		return MaxInk
	}
	return inkAt(v.(*Painter), runtime.ChainHeight())
}

// PixelAt returns the palette index at (x, y).
func PixelAt(x, y int) int {
	if x < 0 || y < 0 || x >= Size || y >= Size {
		panic("out of bounds")
	}
	return int(canvas[y*Size+x])
}

// Canvas returns the wall as 1024 hex digits, row by row.
func Canvas() string { return encode(canvas) }

// Strokes returns the lifetime number of pixels painted.
func Strokes() int { return strokes }

func inkAt(p *Painter, h int64) int64 {
	ink := p.ink + (h - p.lastSeen)
	if ink > MaxInk {
		ink = MaxInk
	}
	return ink
}

func getPainter(a address) *Painter {
	if v := painters.Get(a.String()); v != nil {
		return v.(*Painter)
	}
	p := &Painter{Addr: a, Index: len(byIndex), ink: MaxInk, lastSeen: runtime.ChainHeight()}
	painters.Set(a.String(), p)
	byIndex = append(byIndex, p)
	return p
}

func takeSnapshot(h int64) {
	snapshots = append(snapshots, encode(canvas))
	snapAt = append(snapAt, h)
	if len(snapshots) > MaxSnapshots {
		snapshots = snapshots[1:]
		snapAt = snapAt[1:]
	}
}

const hexDigits = "0123456789abcdef"

func encode(c []byte) string {
	var b strings.Builder
	for _, v := range c {
		b.WriteByte(hexDigits[v])
	}
	return b.String()
}

func decode(s string) []byte {
	out := make([]byte, len(s))
	for i := 0; i < len(s); i++ {
		out[i] = byte(strings.IndexByte(hexDigits, s[i]))
	}
	return out
}
