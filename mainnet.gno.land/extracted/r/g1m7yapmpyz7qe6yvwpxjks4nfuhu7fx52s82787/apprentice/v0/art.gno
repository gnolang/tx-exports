package apprentice

import (
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// The realm draws its own pictures: every image on these pages is voxel-style
// pixel art, generated here on chain from sprites stored as strings. One
// character is one block; '.' is empty.

func img(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func svgOpen(b *strings.Builder, w, h int) {
	b.WriteString(ufmt.Sprintf("<svg xmlns='http://www.w3.org/2000/svg' width='%d' height='%d' viewBox='0 0 %d %d' shape-rendering='crispEdges'>", w, h, w, h))
}

// block maps a sprite character to its color.
func block(ch byte) string {
	switch ch {
	case 'G':
		return "#4a9e3a" // grass, hat
	case 'g':
		return "#2f7a2b" // dark grass
	case 'H':
		return "#7cc95a" // light grass
	case 'S':
		return "#f2b58c" // skin
	case 'N':
		return "#e2705a" // nose
	case 'E':
		return "#1e1a18" // ink
	case 'W':
		return "#f4f3ee" // beard
	case 'w':
		return "#cfcfc6" // beard shade, pencil lines
	case 'B':
		return "#2f55a4" // tunic
	case 'b':
		return "#213d7a" // tunic shade
	case 'L':
		return "#6b4423" // dark wood
	case 'l':
		return "#9a6a3c" // light wood
	case 'Y':
		return "#e3b341" // gold
	case 'y':
		return "#a87e22" // gold shade
	case 'K':
		return "#3b2a1f" // boots
	case 'D':
		return "#8b5a2b" // dirt
	case 'd':
		return "#6e4521" // dark dirt
	case 'T':
		return "#8d8d8d" // stone
	case 't':
		return "#6b6b6b" // dark stone
	case 'A':
		return "#4fa3e0" // water
	case 'a':
		return "#a8dcf7" // light water, glass
	case 'C':
		return "#ffffff" // cloud
	case 'c':
		return "#f7c6b5" // sunset cloud
	case 'R':
		return "#c8423a" // red
	case 'P':
		return "#fbf3e2" // paper
	case 'O':
		return "#e8a13a" // ale
	case 'F':
		return "#fff8ea" // foam
	case 'U':
		return "#c07a3a" // bronze
	case 'u':
		return "#8a5424"
	case 'V':
		return "#b9c3cc" // silver
	case 'v':
		return "#7d8790"
	}
	return "#ff00ff"
}


// canvas is a grid of blocks. Later draws cover earlier ones, and the SVG
// comes out as one path per color, which keeps a busy scene small.
type canvas struct {
	w, h, u int
	cells   []byte
}

func newCanvas(w, h, u int) *canvas {
	return &canvas{w: w, h: h, u: u, cells: make([]byte, w*h)}
}

func (cv *canvas) set(c, r int, ch byte) {
	if c >= 0 && c < cv.w && r >= 0 && r < cv.h && ch != '.' && ch != ' ' {
		cv.cells[r*cv.w+c] = ch
	}
}

func (cv *canvas) sprite(rows []string, c0, r0 int) {
	for r, row := range rows {
		for c := 0; c < len(row); c++ {
			cv.set(c0+c, r0+r, row[c])
		}
	}
}

// paths collects path data per color, in first-use order.
type paths struct {
	order []byte
	d     map[byte]*strings.Builder
}

func newPaths() *paths { return &paths{d: map[byte]*strings.Builder{}} }

func (p *paths) rect(ch byte, x, y, w, h int) {
	sb, ok := p.d[ch]
	if !ok {
		sb = &strings.Builder{}
		p.d[ch] = sb
		p.order = append(p.order, ch)
	}
	ws := strconv.Itoa(w)
	sb.WriteString("M" + strconv.Itoa(x) + " " + strconv.Itoa(y) + "h" + ws + "v" + strconv.Itoa(h) + "h-" + ws + "z")
}

func (p *paths) write(b *strings.Builder) {
	for _, ch := range p.order {
		b.WriteString("<path fill='" + block(ch) + "' d='" + p.d[ch].String() + "'/>")
	}
}

// svg writes the canvas with its top left at (x0, y0).
func (cv *canvas) svg(b *strings.Builder, x0, y0 int) {
	p := newPaths()
	u := cv.u
	for r := 0; r < cv.h; r++ {
		for c := 0; c < cv.w; {
			ch := cv.cells[r*cv.w+c]
			if ch == 0 {
				c++
				continue
			}
			run := 1
			for c+run < cv.w && cv.cells[r*cv.w+c+run] == ch {
				run++
			}
			p.rect(ch, x0+c*u, y0+r*u, run*u, u)
			c += run
		}
	}
	p.write(b)
}

// sky paints a two-stop gradient background.
func sky(b *strings.Builder, w, h int, top, bottom string) {
	b.WriteString("<defs><linearGradient id='s' x1='0' y1='0' x2='0' y2='1'><stop offset='0' stop-color='" + top + "'/><stop offset='1' stop-color='" + bottom + "'/></linearGradient></defs>")
	b.WriteString(ufmt.Sprintf("<rect width='%d' height='%d' fill='url(#s)'/>", w, h))
}

// The pixel font: 5x7 glyphs, '#' is a block.
const glyphChars = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/÷"

var glyphs = [...]string{
	".###.#...##...#######...##...##...#", // A
	"####.#...##...#####.#...##...#####.", // B
	".###.#...##....#....#....#...#.###.", // C
	"####.#...##...##...##...##...#####.", // D
	"######....#....####.#....#....#####", // E
	"######....#....####.#....#....#....", // F
	".###.#...##....#.####...##...#.####", // G
	"#...##...##...#######...##...##...#", // H
	".###...#....#....#....#....#...###.", // I
	"..###...#....#....#....#.#..#..##..", // J
	"#...##..#.#.#..##...#.#..#..#.#...#", // K
	"#....#....#....#....#....#....#####", // L
	"#...###.###.#.##.#.##...##...##...#", // M
	"#...##...###..##.#.##..###...##...#", // N
	".###.#...##...##...##...##...#.###.", // O
	"####.#...##...#####.#....#....#....", // P
	".###.#...##...##...##.#.##..#..##.#", // Q
	"####.#...##...#####.#.#..#..#.#...#", // R
	".#####....#.....###.....#....#####.", // S
	"#####..#....#....#....#....#....#..", // T
	"#...##...##...##...##...##...#.###.", // U
	"#...##...##...##...##...#.#.#...#..", // V
	"#...##...##...##.#.##.#.##.#.#.#.#.", // W
	"#...##...#.#.#...#...#.#.#...##...#", // X
	"#...##...#.#.#...#....#....#....#..", // Y
	"#####....#...#...#...#...#....#####", // Z
	".###.#...##..###.#.###..##...#.###.", // 0
	"..#...##....#....#....#....#...###.", // 1
	".###.#...#....#...#...#...#...#####", // 2
	"####.....#....#.###.....#....#####.", // 3
	"...#...##..#.#.#..#.#####...#....#.", // 4
	"######....####.....#....##...#.###.", // 5
	".###.#....#....####.#...##...#.###.", // 6
	"#####....#...#...#...#....#....#...", // 7
	".###.#...##...#.###.#...##...#.###.", // 8
	".###.#...##...#.####....#....#.###.", // 9
	"....#...#....#...#...#....#...#....", // /
	"......." + "#......." + "#####" + "......." + "#.......", // ÷
}

// textWidth is the width in pixels of s drawn at u pixels per block.
func textWidth(s string, u int) int {
	n := len([]rune(s))
	if n == 0 {
		return 0
	}
	return (n*6 - 1) * u
}

// text draws s in the pixel font. With shadow != 0, a copy offset by one
// block goes underneath, like letters carved in relief.
func text(b *strings.Builder, s string, x, y, u int, face, shadow byte) {
	p := newPaths()
	if shadow != 0 {
		textPass(p, s, x+u, y+u, u, shadow)
	}
	textPass(p, s, x, y, u, face)
	p.write(b)
}

func textPass(p *paths, s string, x, y, u int, ch byte) {
	for _, r := range strings.ToUpper(s) {
		g := glyphAt(r)
		for row := 0; row < 7 && g != ""; row++ {
			line := g[row*5 : row*5+5]
			for c := 0; c < 5; {
				if line[c] != '#' {
					c++
					continue
				}
				run := 1
				for c+run < 5 && line[c+run] == '#' {
					run++
				}
				p.rect(ch, x+c*u, y+row*u, run*u, u)
				c += run
			}
		}
		x += 6 * u
	}
}

// glyphAt returns the glyph for r, or "" for a space or an unknown rune.
func glyphAt(r rune) string {
	i := 0
	for _, g := range glyphChars {
		if g == r {
			return glyphs[i]
		}
		i++
	}
	return ""
}

var gnome = []string{
	".....GG.....",
	".....GGg....",
	"....GGGg....",
	"....GGGg....",
	"...GGGGGg...",
	"...GGGGGg...",
	"..GGGGGGGg..",
	".gggggggggg.",
	"..SSSSSSSS..",
	"..SESSSSES..",
	"..SSSNNSSS..",
	".WWSSNNSSWW.",
	".WWWWWWWWWW.",
	"BBWWWWWWWWBB",
	"BBBwWWWWwBBB",
	"SBBBwWWwBBBS",
	".LLLLYYLLLL.",
	".BBBBBBBBBB.",
	".bBBB..BBBb.",
	".KKKK..KKKK.",
}

var cloud = []string{
	"...cccc.....",
	".ccCCCCcc...",
	"cCCCCCCCCcc.",
}

var spriteBook = []string{
	"..........................RR",
	".........................RRR",
	"........................RRR.",
	"PPPPPPPPPPPPdPPPPPPPPPPRRR..",
	"PwwwwwwwwwPPdPPwwwwwwwRRP...",
	"PPPPPPPPPPPPdPPPPPPPPRRPP...",
	"PwwwwwwwPPPPdPPwwwwwwEPPP...",
	"PPPPPPPPPPPPdPPPPPPPEPPPP...",
	"PwwwwwwwwwPPdPPwwwPPPPPPP...",
	"PPPPPPPPPPPPdPPPPPPPPPPPP...",
	"PwwwwwPPPPPPdPPPPPPPPPPPP...",
	"PPPPPPPPPPPPdPPPPPPPPPPPP...",
	"LLLLLLLLLLLLLLLLLLLLLLLLLL..",
	".llllllllllllllllllllllll...",
}

var spriteStall = []string{
	"RRRPPPRRRPPPRRRPPPRRRPPP",
	"RRRPPPRRRPPPRRRPPPRRRPPP",
	"RRRPPPRRRPPPRRRPPPRRRPPP",
	".RR.PP.RR.PP.RR.PP.RR.P.",
	".L....................L.",
	".L....................L.",
	".L....................L.",
	".L...OO..GG..OO..GG...L.",
	".L..OOOOGGGGOOOOGGGG..L.",
	".LLLLLLLLLLLLLLLLLLLLLL.",
	".llllllllllllllllllllll.",
	".l....................l.",
	".l....................l.",
}

var spriteMug = []string{
	"FFFFF..",
	"FFFFF..",
	"OOOOOL.",
	"OYOOO.L",
	"OYOOO.L",
	"OYOOOL.",
	"OOOOO..",
	"LLLLL..",
}

var spriteScroll = []string{
	"LllllllllllllllllllL",
	"LllllllllllllllllllL",
	".PPPPPPPPPPPPPPPPPP.",
	".PGGGGPAAAAAAPPPPPP.",
	".PPPPPPPPPPPPPPPPPP.",
	".PPPwwwwwwwwwwPPPPP.",
	".PPPPPPPPPPPPPPPPPP.",
	".PPPwwwwwwwPPPPPPPP.",
	".PPPPPPPPPPPPPPPPPP.",
	".PPPwwwwwwwwwPPPPPP.",
	".PPPPPPPPPPPPPPPPPP.",
	".POOOOOPPPPPPPPPPPP.",
	"LllllllllllllllllllL",
	"LllllllllllllllllllL",
}

var spriteLens = []string{
	"..KKKKK...",
	".KaaaaaK..",
	"KaaCaaaaK.",
	"KaCaaaaaK.",
	"KaaaaaaaK.",
	".KaaaaaK..",
	"..KKKKKL..",
	".......LL.",
	"........LL",
}


// mix picks a block for (c, r) from a fixed, noisy-looking pattern.
func mix(c, r int, a, b byte, every int) byte {
	if (c*31+r*17)%every == 0 {
		return b
	}
	return a
}

// island draws a floating block of land: grass, dirt, then stone tapering
// to a ragged point, from column c0 to c1 starting at row top.
func (cv *canvas) island(c0, c1, top int) {
	cut := []int{0, 0, 0, 0, 2, 5, 9, 13, 18, 23}
	for i, k := range cut {
		r := top + i
		for c := c0 + k; c <= c1-k; c++ {
			if i > 3 && (c*7+r*3)%4 == 0 && (c == c0+k || c == c1-k) {
				continue
			}
			var ch byte
			switch {
			case i == 0:
				ch = mix(c, r, 'G', 'H', 4)
			case i == 1:
				ch = mix(c, r, 'g', 'D', 3)
			case i < 4:
				ch = mix(c, r, 'D', 'd', 3)
			default:
				ch = mix(c, r, 'T', 't', 3)
			}
			cv.set(c, r, ch)
		}
	}
}

// tree draws a round leafy tree with its trunk base at (c, base).
func (cv *canvas) tree(c, base int) {
	for r := base - 8; r < base; r++ {
		cv.set(c, r, 'L')
		cv.set(c+1, r, 'l')
	}
	for r := base - 16; r <= base-7; r++ {
		for cc := c - 6; cc <= c+7; cc++ {
			x, y := 2*(cc-c)-1, 2*(r-(base-12))-1
			if 81*x*x+196*y*y > 15876 {
				continue
			}
			ch := mix(cc, r, 'G', 'H', 5)
			if y > 3 {
				ch = mix(cc, r, 'g', 'G', 4)
			}
			cv.set(cc, r, ch)
		}
	}
}

// heroSVG is the course banner: a gnome on a floating island at sunset.
func heroSVG() string {
	var b strings.Builder
	svgOpen(&b, 720, 240)
	sky(&b, 720, 240, "#3b6fb6", "#f6b98a")
	cv := newCanvas(120, 40, 6)
	cv.island(4, 50, 28)
	for r := 29; r < 40; r++ { // a waterfall off the island's edge
		cv.set(51, r, mix(51, r, 'A', 'a', 2))
		cv.set(52, r, mix(52, r, 'a', 'A', 2))
	}
	cv.tree(12, 28)
	cloudDrift(&b, 12, 18, 6, 720, 70)
	cloudDrift(&b, 552, 180, 6, 720, 90)
	cloudDrift(&b, 624, 12, 6, 720, 55)
	cv.svg(&b, 0, 0)
	b.WriteString("<g>" + bob("0.9s", 6))
	spriteAt(&b, gnome, 156, 48, 6)
	b.WriteString("</g>")
	text(&b, "Apprentice", 336, 72, 6, 'F', 'L')
	text(&b, "the chain grades your homework", 338, 132, 2, 'F', 'L')
	b.WriteString("</svg>")
	return b.String()
}

func heroSign() string {
	return img("Apprentice: a gnome on a floating island. The chain grades your homework.", heroSVG())
}

// lessonSVG is a small scene for each lesson, on a strip of grass.
func lessonSVG(n int) string {
	var b strings.Builder
	svgOpen(&b, 220, 120)
	sky(&b, 220, 120, "#8cc8f0", "#e6f5ff")
	cv := newCanvas(44, 24, 5)
	cloudDrift(&b, 150, 10, 5, 220, 40)
	for c := 0; c < 44; c++ {
		cv.set(c, 20, mix(c, 20, 'G', 'H', 4))
		cv.set(c, 21, mix(c, 21, 'g', 'D', 3))
		cv.set(c, 22, mix(c, 22, 'D', 'd', 3))
		cv.set(c, 23, mix(c, 23, 'd', 'D', 3))
	}
	switch n {
	case 1: // sign the guestbook
		cv.sprite(spriteBook, 8, 6)
	case 2: // set up your stall
		cv.sprite(spriteStall, 10, 7)
	case 3: // split the bill
		for i := 0; i < 3; i++ {
			cv.sprite(spriteMug, 6+i*9, 12)
		}
	case 4: // read the recipe
		cv.sprite(spriteScroll, 8, 6)
		cv.sprite(spriteLens, 22, 10)
	}
	cv.svg(&b, 0, 0)
	if n == 3 {
		text(&b, "÷3", 165, 65, 3, 'E', 0)
	}
	b.WriteString("</svg>")
	return b.String()
}

func lessonArt(n int) string {
	return img(lessons[n-1].title, lessonSVG(n))
}

// medalSVG is a learner's rank medal: a block disc in the rank's metal, the
// rank's initial, one cube per lesson passed, and the rank's name.
func medalSVG(rank string, passed int) string {
	face, edge := byte('T'), byte('t')
	switch rank {
	case "Apprentice":
		face, edge = 'U', 'u'
	case "Journeyman":
		face, edge = 'V', 'v'
	case "Master":
		face, edge = 'Y', 'y'
	}
	label := rank
	if label == "" {
		label = "Visitor"
	}
	var b strings.Builder
	svgOpen(&b, 200, 200)
	cv := newCanvas(25, 19, 8)
	for r := 0; r <= 18; r++ {
		for c := 3; c <= 21; c++ {
			dx, dy := c-12, r-9
			if d := dx*dx + dy*dy; d <= 85 {
				ch := face
				if d >= 60 {
					ch = edge
				}
				cv.set(c, r, ch)
			}
		}
	}
	cv.svg(&b, 0, 0)
	text(&b, label[:1], 85, 55, 6, 'F', edge)
	p := newPaths()
	for i := 0; i < lessonCount; i++ {
		top, body := byte('w'), byte('T')
		if i < passed {
			top, body = 'H', 'G'
		}
		x := 51 + i*26
		p.rect(top, x, 158, 20, 4)
		p.rect(body, x, 162, 20, 12)
	}
	p.write(&b)
	text(&b, label, 100-textWidth(label, 2)/2, 184, 2, 'E', 0)
	b.WriteString("</svg>")
	return b.String()
}

func medal(rank string, passed int) string {
	label := rank
	if label == "" {
		label = "Visitor"
	}
	return img("Medal: "+label+", "+ufmt.Sprintf("%d of %d lessons", passed, lessonCount), medalSVG(rank, passed))
}

// ---------------------------------------------------------------------------
// Motion. These SVGs are shown as images, which can't run scripts but do run
// SVG animation, so the art on gnoweb moves without any JavaScript.

// spriteAt draws a sprite as one path per color at (x0, y0).
func spriteAt(b *strings.Builder, rows []string, x0, y0, u int) {
	p := newPaths()
	for r, row := range rows {
		for c := 0; c < len(row); {
			ch := row[c]
			if ch == '.' {
				c++
				continue
			}
			run := 1
			for c+run < len(row) && row[c+run] == ch {
				run++
			}
			p.rect(ch, x0+c*u, y0+r*u, run*u, u)
			c += run
		}
	}
	p.write(b)
}

// bob is a two-frame hop, written inside the group it moves.
func bob(dur string, dy int) string {
	return "<animateTransform attributeName='transform' type='translate' values='0 0;0 -" + strconv.Itoa(dy) +
		"' dur='" + dur + "' calcMode='discrete' repeatCount='indefinite'/>"
}

// cloudDrift draws a cloud that drifts right across a scene w pixels wide
// and wraps around, taking secs seconds a lap. It is drawn just off the left
// edge, and the animation begins partway through its lap (a negative begin),
// so at time zero the cloud sits at (x, y).
func cloudDrift(b *strings.Builder, x, y, u, w, secs int) {
	cw := 12 * u
	lap := w + cw
	ahead := secs * (x + cw) * 10 / lap // tenths of a second
	b.WriteString("<g><animateTransform attributeName='transform' type='translate' values='0 0;" + strconv.Itoa(lap) +
		" 0' dur='" + strconv.Itoa(secs) + "s' begin='-" + strconv.Itoa(ahead/10) + "." + strconv.Itoa(ahead%10) +
		"s' repeatCount='indefinite'/>")
	spriteAt(b, cloud, -cw, y, u)
	b.WriteString("</g>")
}

// hats maps a rank to the sprite characters of its hat color.
func hatFor(rank string) (byte, byte) {
	switch rank {
	case "Apprentice":
		return 'U', 'u'
	case "Journeyman":
		return 'V', 'v'
	case "Master":
		return 'Y', 'y'
	}
	return 'G', 'g'
}

func gnomeIn(main, edge byte) []string {
	rows := make([]string, len(gnome))
	for i, row := range gnome {
		row = strings.ReplaceAll(row, "G", string(main))
		rows[i] = strings.ReplaceAll(row, "g", string(edge))
	}
	return rows
}

// groundSVG is the strip of grass and dirt that separates sections.
func groundSVG() string {
	var b strings.Builder
	svgOpen(&b, 720, 24)
	b.WriteString("<defs><pattern id='d' width='16' height='16' y='8' patternUnits='userSpaceOnUse'>" +
		"<rect width='16' height='16' fill='" + block('D') + "'/>" +
		"<rect width='8' height='8' fill='" + block('d') + "'/><rect x='8' y='8' width='8' height='8' fill='" + block('d') + "'/></pattern></defs>")
	b.WriteString("<rect width='720' height='24' fill='url(#d)'/>")
	b.WriteString("<rect width='720' height='6' fill='" + block('G') + "'/><rect y='6' width='720' height='2' fill='" + block('H') + "'/>")
	b.WriteString("</svg>")
	return b.String()
}

func ground() string { return img("", groundSVG()) }

// classSVG is the class on its island: one gnome per learner, newest first,
// hat colored by rank, each wandering at its own pace.
func classSVG(addrs []string) string {
	const max = 20
	if len(addrs) > max {
		addrs = addrs[:max]
	}
	var b strings.Builder
	svgOpen(&b, 720, 220)
	sky(&b, 720, 220, "#3b6fb6", "#f6b98a")
	cloudDrift(&b, 40, 18, 6, 720, 80)
	cloudDrift(&b, 520, 40, 6, 720, 60)
	cv := newCanvas(120, 37, 6)
	cv.island(3, 116, 26)
	cv.svg(&b, 0, 0)
	text(&b, "The class", 24, 24, 4, 'F', 'L')
	count := ufmt.Sprintf("%d on the island", len(addrs))
	if len(addrs) == 0 {
		count = "nobody here yet"
	}
	text(&b, count, 24, 64, 2, 'F', 'L')
	// one definition per hat color in use, then a <use> per learner
	used := map[string]bool{}
	ranks := make([]string, len(addrs))
	for i, a := range addrs {
		r := "Visitor"
		if l := getLearner(address(a)); l != nil && l.rank() != "" {
			r = l.rank()
		}
		ranks[i] = r
		used[r] = true
	}
	if len(addrs) == 0 {
		used["Visitor"] = true
	}
	b.WriteString("<defs>")
	for _, r := range []string{"Visitor", "Apprentice", "Journeyman", "Master"} {
		if used[r] {
			b.WriteString("<g id='" + r + "'>")
			m, e := hatFor(r)
			spriteAt(&b, gnomeIn(m, e), 0, 0, 3)
			b.WriteString("</g>")
		}
	}
	b.WriteString("</defs>")
	if len(addrs) == 0 {
		b.WriteString("<g transform='translate(342 96)'><g>" + bob("0.9s", 3) + "<use href='#Visitor'/></g></g>")
	}
	step := 640 / (len(addrs) + 1)
	for i, a := range addrs {
		h := hash(a)
		x := 40 + (i+1)*step - 18
		walk := 12 + int(h%28)
		secs := 6 + int((h>>8)%10)
		if (h>>16)%2 == 0 {
			walk = -walk
		}
		b.WriteString(ufmt.Sprintf("<g transform='translate(%d 96)'><g>", x))
		b.WriteString("<animateTransform attributeName='transform' type='translate' values='0 0;" + strconv.Itoa(walk) +
			" 0;0 0' dur='" + strconv.Itoa(secs) + "s' repeatCount='indefinite'/>")
		b.WriteString("<g>" + bob("0.5s", 3) + "<use href='#" + ranks[i] + "'/></g></g></g>")
	}
	b.WriteString("</svg>")
	return b.String()
}

func classArt(addrs []string) string {
	return img(ufmt.Sprintf("The class: %d learners on a floating island", len(addrs)), classSVG(addrs))
}
