package ui

import (
	"crypto/sha256"

	"gno.land/p/nym-bobkit001/svg/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Identicon draws a symmetric 5×5 pattern derived from seed, so the same
// address always gets the same picture and different ones look different.
// size is in pixels (clamped to 8..256).
func Identicon(seed string, size int) string {
	if size < 8 {
		size = 8
	}
	if size > 256 {
		size = 256
	}
	d := svg.New(float64(size), float64(size))
	drawIdenticon(d, seed, 0, 0, float64(size))
	return d.Image("identicon")
}

// drawIdenticon draws the pattern for seed into d at (x, y).
func drawIdenticon(d *svg.Doc, seed string, x, y, size float64) {
	h := sha256.Sum256([]byte(seed))
	color := svg.Color(int(h[0]))
	cell := size / 5
	d.Rect(x, y, size, size, size/5, color, "fill-opacity", "0.18")
	for row := 0; row < 5; row++ {
		for col := 0; col < 3; col++ {
			if h[1+row*3+col]&1 == 0 {
				continue
			}
			d.Rect(x+float64(col)*cell, y+float64(row)*cell, cell, cell, 0, color)
			if col < 2 {
				d.Rect(x+float64(4-col)*cell, y+float64(row)*cell, cell, cell, 0, color)
			}
		}
	}
}

// Address shows a gno address as an identicon beside the shortened
// address, drawn as one image. A string that is not a valid g1 address is
// shown as plain text.
//
// The image is not a link: gnoweb puts its own icon after every link to a
// user or another realm, and after a block image that icon lands on top of
// the identicon. Link the address yourself next to it if you need to.
func Address(addr string) string {
	return User(addr, "")
}

// User is Address with a display name in place of the shortened address.
// The name is text.
func User(addr, name string) string {
	a := sanitize.BechString(addr, "g")
	if a == "" {
		if name != "" {
			return Text(name)
		}
		return Text(addr)
	}
	label := oneLine(name)
	if label == "" {
		label = ShortAddress(a)
	}
	label = svg.Truncate(label, 13, 220)
	const size, gap = 18.0, 7.0
	w := size + gap + ceil(svg.TextWidth(label, 13))
	d := svg.New(w, 22)
	drawIdenticon(d, a, 0, 2, size)
	d.Text(size+gap, 15.5, label, 13, svg.Start, svg.Ink, 600)
	return d.Image(label)
}
