package growth

import (
	"strconv"
	"strings"
)

// SVG for a grown tree. Integer coordinates only and one <defs> block reused with
// <use>, so the string stays small enough for a realm to write. The drawing is
// byte for byte the one prototype/first-frame/draw.mjs makes.

const (
	ink   = "#1E1512"
	bark  = "#4A372D"
	raffia = "#E9D59C"
	cutFace = "#F4E7C4"
)

var blossomHex = [8]string{"#FFFFFF", "#FFC4D4", "#EE5C8E", "#B80F3A", "#FF9533", "#FFD426", "#6E3FB8", "#F2503B"}
var leafHex = [4]string{"#3F6E24", "#6C9A2E", "#2F5A46", "#8E3B2F"}
var heartHex = [8]string{"#FFB21E", "#B80F3A", "#FFE27A", "#FFD426", "#FFF1C2", "#FF7A1A", "#FFD426", "#FFE27A"}

func it(n int) string { return strconv.Itoa(n) }

// at is "x y" of the point len units from (x, y) in direction deg.
func at(x, y, ln, deg int) string {
	dx, dy := along(ln, deg)
	return it(x+dx) + " " + it(y+dy)
}

// petals: five round petals as one outline
func petals(r int) string {
	notch := div(r*44, 100)
	swell := div(r*130, 100)
	var b strings.Builder
	for i := 0; i < 5; i++ {
		a := -90 + i*72
		if i == 0 {
			b.WriteString("M" + at(0, 0, notch, a-36))
		}
		b.WriteString("C" + at(0, 0, swell, a-33) + " " + at(0, 0, swell, a+33) + " " + at(0, 0, notch, a+36))
	}
	b.WriteString("Z")
	return b.String()
}

func symbols(woods []Wood) string {
	var defs strings.Builder
	var done [8]bool
	var doneLeaf [4]bool
	for _, w := range woods {
		if !done[w.Blossom] {
			done[w.Blossom] = true
			c := blossomHex[w.Blossom]
			faceR := [3]int{128, 158, 196}
			for s, r := range faceR {
				heart := `<circle r="` + it(div(r*20, 100)) + `" fill="` + heartHex[w.Blossom] + `"/>`
				for k := 0; k < 5; k++ {
					x, y := along(div(r*40, 100), -54+k*72)
					heart += `<circle cx="` + it(x) + `" cy="` + it(y) + `" r="` + it(div(r*6, 100)) + `" fill="` + ink + `"/>`
				}
				defs.WriteString(`<g id="f` + it(w.Blossom) + "-" + it(s) + `"><path d="` + petals(r) + `" fill="` + c + `" stroke="` + ink + `" stroke-width="17" stroke-linejoin="round"/>` + heart + `</g>`)
			}
			// seen from the side: three overlapping petals standing in their calyx
			for s, r := range sideR {
				q := func(a, b int) string { return it(div(r*a, 100)) + " " + it(div(r*b, 100)) }
				back := "M" + q(0, 40) + "C" + q(-64, 18) + " " + q(-62, -100) + " " + q(0, -106) + "C" + q(62, -100) + " " + q(64, 18) + " " + q(0, 40) + "Z"
				flank := func(m int) string {
					return "M" + q(-3*m, 46) + "C" + q(-84*m, 52) + " " + q(-122*m, -26) + " " + q(-88*m, -70) + "C" + q(-44*m, -76) + " " + q(-2*m, -24) + " " + q(-3*m, 46) + "Z"
				}
				calyx := "M" + q(-38, 24) + "Q" + q(0, 52) + " " + q(38, 24) + "Q" + q(30, 60) + " " + q(12, 64) + "L" + q(10, 94) + "L" + q(-10, 94) + "L" + q(-12, 64) + "Q" + q(-30, 60) + " " + q(-38, 24) + "Z"
				defs.WriteString(`<g id="p` + it(w.Blossom) + "-" + it(s) + `" fill="` + c + `" stroke="` + ink + `" stroke-width="15" stroke-linejoin="round"><path d="` + back + `"/><path d="` + flank(1) + `"/><path d="` + flank(-1) + `"/><path d="` + calyx + `" fill="` + ink + `" stroke="none"/></g>`)
			}
			defs.WriteString(`<g id="u` + it(w.Blossom) + `"><path d="M0 -84C66 -40 64 40 0 52C-64 40 -66 -40 0 -84Z" fill="` + c + `" stroke="` + ink + `" stroke-width="17" stroke-linejoin="round"/><path d="M-46 16Q0 46 46 16Q40 58 17 64L15 96L-15 96L-17 64Q-40 58 -46 16Z" fill="` + ink + `"/></g>`)
		}
		if !doneLeaf[w.Leaf] {
			doneLeaf[w.Leaf] = true
			for s, l := range [2]int{230, 300} {
				h := div(l*42, 100)
				defs.WriteString(`<g id="l` + it(w.Leaf) + "-" + it(s) + `"><path d="M0 0Q` + it(div(l, 2)) + " " + it(-h) + " " + it(l) + " 0Q" + it(div(l, 2)) + " " + it(h) + ` 0 0Z" fill="` + leafHex[w.Leaf] + `" stroke="` + ink + `" stroke-width="13" stroke-linejoin="round"/><path d="M0 0H` + it(div(l*7, 10)) + `" stroke="` + ink + `" stroke-width="9"/></g>`)
			}
		}
	}
	return "<defs>" + defs.String() + "</defs>"
}

// normal is the unit normal scaled to half a width, from direction (dx, dy).
func normal(dx, dy, half int) (int, int) {
	n := isqrt(dx*dx + dy*dy)
	if n == 0 {
		n = 1
	}
	return div(-dy*half, n), div(dx*half, n)
}

func limb(s Seg) string {
	h0 := div(s.W0, 2)
	h1 := div(s.W1, 2)
	hm := div(h0+h1, 2)
	ax, ay := normal(s.CX-s.X0, s.CY-s.Y0, h0)
	mx, my := normal(s.X1-s.X0, s.Y1-s.Y0, hm)
	bx, by := normal(s.X1-s.CX, s.Y1-s.CY, h1)
	d := "M" + it(s.X0+ax) + " " + it(s.Y0+ay) + "Q" + it(s.CX+mx) + " " + it(s.CY+my) + " " + it(s.X1+bx) + " " + it(s.Y1+by) +
		"L" + it(s.X1-bx) + " " + it(s.Y1-by) + "Q" + it(s.CX-mx) + " " + it(s.CY-my) + " " + it(s.X0-ax) + " " + it(s.Y0-ay) + "Z"
	// the root flare is its own path: sharing one with the limb cut a hole in it
	flare := ""
	if s.Parent < 0 {
		// it joins low down, on the very edges the trunk is drawn with
		t := 150
		u := 1000 - t
		edge := func(sg int) (int, int) {
			return div(u*u*(s.X0+sg*ax)+2*u*t*(s.CX+sg*mx)+t*t*(s.X1+sg*bx), 1000000),
				div(u*u*(s.Y0+sg*ay)+2*u*t*(s.CY+sg*my)+t*t*(s.Y1+sg*by), 1000000)
		}
		e1x, e1y := edge(1)
		e2x, e2y := edge(-1)
		lx, ly, rx, ry := e1x, e1y, e2x, e2y
		if e2x < e1x {
			lx, ly, rx, ry = e2x, e2y, e1x, e1y
		}
		foot := div(s.W0*90, 100)
		flare = "<path d=\"M" + it(s.X0-foot) + " 0Q" + it(lx+12) + " -60 " + it(lx+6) + " " + it(ly) + "L" + it(rx-6) + " " + it(ry) + "Q" + it(rx-12) + " -60 " + it(s.X0+foot) + " 0Z\"/>"
	}
	// a grafted stock ends in a slanting shoulder; every other end is rounded
	end := `<circle cx="` + it(s.X1) + `" cy="` + it(s.Y1) + `" r="` + it(h1) + `"/>`
	if s.Cut {
		dx, dy := along(150, s.Ang)
		end = `<path d="M` + it(s.X1+bx) + " " + it(s.Y1+by) + "L" + it(s.X1+div(bx*85, 100)+dx) + " " + it(s.Y1+div(by*85, 100)+dy) + "L" + it(s.X1-bx) + " " + it(s.Y1-by) + `Z"/>`
	}
	return `<path d="` + d + `"/>` + flare + end
}

// bands: bark of plum and cherry, uneven marks running in from the edge of old wood
func bands(s Seg) string {
	if s.W1 < 200 {
		return ""
	}
	var b strings.Builder
	count := 2 + int(mix(uint32(s.ID), s.Wood+1, 29)%3)
	for k := 0; k < count; k++ {
		t := div(1000*k, count) + 90 + int(mix(uint32(s.ID), s.Wood+1, 30+k)%uint32(div(700, count)))
		px, py := bezPoint(s.X0, s.Y0, s.CX, s.CY, s.X1, s.Y1, t)
		w := s.W0 + div((s.W1-s.W0)*t, 1000)
		h := mix(uint32(s.ID), s.Wood+1, 40+k)
		side := sign(h)
		reach := 25 + int((h>>3)%50)
		thick := div(w, 14) + int((h>>9)%24)
		ex, ey := normal(s.X1-s.X0, s.Y1-s.Y0, (div(w, 2)-8)*side)
		ix, iy := normal(s.X1-s.X0, s.Y1-s.Y0, (div(w, 2)-div(w*reach, 100))*side)
		mx := px + div(ex+ix, 2)
		my := py + div(ey+iy, 2)
		b.WriteString(`<path d="M` + it(px+ex) + " " + it(py+ey) + "Q" + it(mx) + " " + it(my) + " " + it(px+ix) + " " + it(py+iy) + "Q" + it(mx) + " " + it(my+thick*2) + " " + it(px+ex) + " " + it(py+ey+thick) + `Z"/>`)
	}
	return b.String()
}

// binding: the union. A slanting cut face in the stock, then flat raffia wound
// round it, turn by uneven turn, following the wood, (eight near-parallel turns; art director ruling 2 Dec).
func binding(u Union, segs []Seg) string {
	stock := segs[u.Segment]
	scion := segs[u.Scion]
	// the wood d units from the union: point, direction (length 1000) and width
	spot := func(d int) (int, int, int, int, int) {
		s := scion
		t := 0
		if d < 0 {
			s = stock
			t = 1000 + div(d*1000, stock.Len)
		} else {
			t = div(d*1000, scion.Len)
		}
		t = imin(imax(t, 0), 1000)
		r := 1000 - t
		x, y := bezPoint(s.X0, s.Y0, s.CX, s.CY, s.X1, s.Y1, t)
		dx := r*(s.CX-s.X0) + t*(s.X1-s.CX)
		dy := r*(s.CY-s.Y0) + t*(s.Y1-s.CY)
		n := isqrt(dx*dx + dy*dy)
		if n == 0 {
			n = 1
		}
		return x, y, div(dx*1000, n), div(dy*1000, n), s.W0 + div((s.W1-s.W0)*t, 1000)
	}
	p := func(d, across int) string {
		x, y, tx, ty, _ := spot(d)
		return it(x+div(-ty*across, 1000)) + " " + it(y+div(tx*across, 1000))
	}
	half := func(d int) int {
		_, _, _, _, w := spot(d)
		return div(w, 2) + 20
	}
	step := div(u.Below+u.Above, 8)
	long := imin(520, div(stock.Len, 5))
	w := u.Width
	low := -u.Below
	face := `<path d="M` + p(low-long, -div(w, 10)) + "Q" + p(low-div(long, 2), div(w*46, 100)) + " " + p(low+step, div(w, 6)) + "Q" + p(low-div(long, 2), -div(w*24, 100)) + " " + p(low-long, -div(w, 10)) + `Z" fill="` + cutFace + `"/>`
	ribbon := func(from, to, band, bow int) string {
		a := half(from)
		b := half(to)
		mid := div(from+to, 2) + bow
		return `<path d="M` + p(from, -a) + "Q" + p(mid, 0) + " " + p(to, b) + "L" + p(to+band, b) + "Q" + p(mid+band, 0) + " " + p(from+band, -a) + `Z"/>`
	}
	var coil strings.Builder
	for k := 0; k < 8; k++ {
		h := mix(uint32(stock.ID), stock.Wood+1, 60+k)
		from := low + k*step
		tilt := sign(h) * div(step*(6+int((h>>1)%17)), 100)
		coil.WriteString(ribbon(from, from+tilt, div(step*(112+int((h>>7)%24)), 100), div(step, 4)))
	}
	// the loose end leaves the wrap on the lower side of the wood, between the cut face and the
	// scion, and hangs clear of both, curling toward the scion
	mid := low + step*4
	x, y, tx, ty, _ := spot(mid)
	a := half(mid)
	side := 1
	if tx < 0 {
		side = -1
	}
	tail := "M" + it(x+div(-ty*a*side, 1000)) + " " + it(y+div(tx*a*side, 1000)) + "q" + it(80*side) + " 25 " + it(95*side) + " 120t" + it(-50*side) + " 140"
	loose := `<path d="` + tail + `" fill="none" stroke="` + ink + `" stroke-width="50" stroke-linecap="round"/><path d="` + tail + `" fill="none" stroke="` + raffia + `" stroke-width="24" stroke-linecap="round"/>`
	return `<g stroke="` + ink + `" stroke-width="15" stroke-linejoin="round">` + face + `</g>` + loose + `<g fill="` + raffia + `" stroke="` + ink + `" stroke-width="15" stroke-linejoin="round">` + coil.String() + `</g>`
}

// TreeMarkup is the tree alone, in tree coordinates (root at 0 0).
func TreeMarkup(g Grown) string {
	var wood, lines, green, bloom, ties strings.Builder
	for _, s := range g.Segments {
		wood.WriteString(limb(s))
		lines.WriteString(bands(s))
	}
	for _, l := range g.Leaves {
		green.WriteString(`<use href="#l` + it(g.Woods[l.Wood].Leaf) + "-" + it(l.Size) + `" transform="translate(` + it(l.X) + " " + it(l.Y) + ") rotate(" + it(l.Rot) + `)"/>`)
	}
	for _, f := range g.Flowers {
		c := g.Woods[f.Wood].Blossom
		id := ""
		if f.Kind == 2 {
			id = "u" + it(c)
		} else if f.Kind == 1 {
			id = "p" + it(c) + "-" + it(f.Size)
		} else {
			id = "f" + it(c) + "-" + it(f.Size)
		}
		bloom.WriteString(`<use href="#` + id + `" transform="translate(` + it(f.X) + " " + it(f.Y) + ") rotate(" + it(f.Rot) + `)"/>`)
	}
	for _, u := range g.Unions {
		ties.WriteString(binding(u, g.Segments))
	}
	return symbols(g.Woods) + `<g fill="` + ink + `">` + wood.String() + `</g><g fill="` + bark + `">` + lines.String() + `</g><g>` + green.String() + `</g><g>` + bloom.String() + `</g><g>` + ties.String() + `</g>`
}

// PictureSVG is a complete picture with its own sky: what the realm serves to gnoweb.
func PictureSVG(g Grown) string {
	pad := 400
	w := imax(g.MaxX-g.MinX+pad*2, 6000)
	top := imin(g.MinY-pad, -6000)
	left := div(g.MinX+g.MaxX, 2) - div(w, 2)
	h := -top + 500
	return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="` + it(left) + " " + it(top) + " " + it(w) + " " + it(h) + `" width="` + it(div(w, 10)) + `" height="` + it(div(h, 10)) + `"><linearGradient id="sky" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#74AEE0"/><stop offset="0.4" stop-color="#A9D0EE"/><stop offset="1" stop-color="#DCEEF8"/></linearGradient><rect x="` + it(left) + `" y="` + it(top) + `" width="` + it(w) + `" height="` + it(h) + `" fill="url(#sky)"/>` + TreeMarkup(g) + `<rect x="` + it(left) + `" y="0" width="` + it(w) + `" height="500" fill="` + ink + `"/></svg>`
}
