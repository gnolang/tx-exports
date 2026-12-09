// Package examplebrush is a tiny example "brush" realm. A brush is any realm
// that drives Tavern Wall on its own behalf: it registers with the wall and
// paints through a cross-call, so every pixel it lays down is attributed to
// THIS realm's own address (not to whoever triggered it) and is paid for out of
// this realm's own paint charges. It exists to show that the wall is open: other
// realms can import it and compose on top of the shared canvas.
package examplebrush

import (
	"strconv"
	"strings"

	wall "gno.land/r/g15pnsjzjqh0743tmmgxy68ya26t2ats5n2xa4xs/tavernwall/v1"
)

// setupDone guards one-time registration. A realm has a single address, so it
// registers with the wall exactly once.
var setupDone bool

// Setup registers this brush with the wall under name (3-20 chars, a-z/0-9/_/-).
// Call it once before Stamp. The wall records the caller — this realm — as a
// brush player with its own charges and points.
func Setup(cur realm, name string) {
	if setupDone {
		panic("examplebrush: already set up")
	}
	wall.Register(cross(cur), name, 0, "")
	setupDone = true
}

// logo is the brush's mark: a small 8-pixel "T", drawn in the given wall color
// at origin (ox, oy). Eight pixels fits one PaintMany call and stays within a
// fresh brush's starting charges.
func logo(ox, oy, color int) string {
	type pt struct{ dx, dy int }
	pts := []pt{
		{0, 0}, {1, 0}, {2, 0}, // top bar
		{1, 1}, {1, 2}, {1, 3}, // stem
		{0, 3}, {2, 3}, // feet
	}
	parts := make([]string, 0, len(pts))
	for _, p := range pts {
		parts = append(parts,
			strconv.Itoa(ox+p.dx)+","+strconv.Itoa(oy+p.dy)+","+strconv.Itoa(color))
	}
	return strings.Join(parts, ";")
}

// Stamp paints the brush's logo at (ox, oy) in the given wall color (0..15),
// spending 8 of this realm's own paint charges via the wall's PaintMany.
func Stamp(cur realm, ox, oy, color int) {
	wall.PaintMany(cross(cur), logo(ox, oy, color))
}
