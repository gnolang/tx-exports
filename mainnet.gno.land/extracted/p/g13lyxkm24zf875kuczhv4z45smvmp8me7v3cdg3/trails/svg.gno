package trails

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Colours of the drawn board.
const (
	ColorA = "#38bdf8" // side A: sky blue
	ColorB = "#fb923c" // side B: orange
)

const (
	cell = 40 // pixels per board cell
	pad  = 20 // border around the board
	top  = 56 // room for the names above the board
	side = Width*cell + 2*pad
	tall = top + Height*cell + pad
	step = 0.22 // seconds per turn in an animated replay
	lead = 0.6  // seconds before the first move
	hold = 2.6  // seconds the final position stays before the replay loops
)

// track is what one side did during a game: the cells its head visited and,
// if it crashed, the direction it tried to move in.
type track struct {
	pts     [][2]int
	crashed bool
	tried   Dir
}

// tracks replays a game and records both sides' paths.
func tracks(seed uint64, replay string, upTo int) (*Game, [2]track) {
	g := NewGame(seed)
	var t [2]track
	for s := 0; s < 2; s++ {
		t[s].pts = append(t[s].pts, g.Pos[s])
	}
	for i := 0; i < len(replay); i++ {
		if upTo >= 0 && g.Turn >= upTo || g.Over() {
			break
		}
		a, b := DecodeTurn(replay[i])
		g.Apply(a, b)
		moves := [2]Dir{a, b}
		for s := 0; s < 2; s++ {
			last := t[s].pts[len(t[s].pts)-1]
			if g.Pos[s] != last {
				t[s].pts = append(t[s].pts, g.Pos[s])
			} else if g.Over() {
				t[s].crashed = g.Result == Draw || g.Result == WinA && s == 1 || g.Result == WinB && s == 0
				t[s].tried = moves[s]
			}
		}
	}
	return g, t
}

// SVG draws a game as a picture: the board, both trails, the heads and any
// crash, with the two names above it. With animate set it draws the whole
// game as a looping replay instead of the position after upTo turns.
// nameA and nameB may be empty.
func SVG(seed uint64, replay string, upTo int, animate bool, nameA, nameB string) string {
	if animate {
		upTo = -1
	}
	var sb strings.Builder
	sb.WriteString("<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 " + itoa(side) + " " + itoa(tall) + "' width='" + itoa(side) + "' height='" + itoa(tall) + "' font-family='Inter,Segoe UI,Helvetica,Arial,sans-serif'>")
	sb.WriteString(defs())
	sb.WriteString("<rect width='" + itoa(side) + "' height='" + itoa(tall) + "' rx='18' fill='url(#bg)'/>")
	board(&sb, seed, replay, upTo, animate, nameA, nameB)
	sb.WriteString("</svg>")
	return sb.String()
}

// Banner draws the arena's title card: the name, a tagline and a few facts
// on the left, and a match playing on a loop on the right. moves may be
// empty, for an empty board.
func Banner(facts []string, seed uint64, replay, nameA, nameB string) string {
	const bw = 1080
	var sb strings.Builder
	sb.WriteString("<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 " + itoa(bw) + " " + itoa(tall) + "' width='" + itoa(bw) + "' height='" + itoa(tall) + "' font-family='Inter,Segoe UI,Helvetica,Arial,sans-serif'>")
	sb.WriteString(defs())
	sb.WriteString("<linearGradient id='title' x1='0' x2='1'><stop offset='0' stop-color='" + ColorA + "'/><stop offset='1' stop-color='" + ColorB + "'/></linearGradient>")
	sb.WriteString("<rect width='" + itoa(bw) + "' height='" + itoa(tall) + "' rx='18' fill='url(#bg)'/>")
	sb.WriteString("<text x='44' y='120' font-size='60' font-weight='800' letter-spacing='1' fill='url(#title)' filter='url(#glow)'>REALM RUMBLE</text>")
	sb.WriteString("<text x='46' y='166' font-size='22' fill='#cbd5e1'>A gno.land game where the players are programs.</text>")
	sb.WriteString("<text x='46' y='196' font-size='22' fill='#cbd5e1'>Read the leader's code, then build a bot to beat it.</text>")
	for i, f := range facts {
		y := itoa(268 + i*48)
		sb.WriteString("<circle cx='56' cy='" + itoa(268+i*48-7) + "' r='7' fill='" + []string{ColorA, ColorB, "#fde047"}[i%3] + "' filter='url(#glow)'/>")
		sb.WriteString("<text x='76' y='" + y + "' font-size='24' font-weight='600' fill='#f1f5f9'>" + esc(f) + "</text>")
	}
	sb.WriteString("<text x='46' y='" + itoa(tall-44) + "' font-size='18' fill='#94a3b8'>Start below: watch, build a bot, or code one.</text>")
	sb.WriteString("<g transform='translate(" + itoa(bw-side) + " 0)'>")
	board(&sb, seed, replay, -1, replay != "", nameA, nameB)
	sb.WriteString("</g></svg>")
	return sb.String()
}

func defs() string {
	return "<defs><filter id='glow' x='-50%' y='-50%' width='200%' height='200%'><feGaussianBlur stdDeviation='4' result='b'/><feMerge><feMergeNode in='b'/><feMergeNode in='SourceGraphic'/></feMerge></filter>" +
		"<pattern id='grid' width='" + itoa(cell) + "' height='" + itoa(cell) + "' patternUnits='userSpaceOnUse'><path d='M " + itoa(cell) + " 0 L 0 0 0 " + itoa(cell) + "' fill='none' stroke='#1e2a4a' stroke-width='1'/></pattern>" +
		"<radialGradient id='bg' cx='50%' cy='40%' r='75%'><stop offset='0' stop-color='#141c3a'/><stop offset='1' stop-color='#070b18'/></radialGradient></defs>"
}

// board writes the names, the board, the trails, the heads and any crash,
// in a side x tall box at the origin.
func board(sb *strings.Builder, seed uint64, replay string, upTo int, animate bool, nameA, nameB string) {
	g, t := tracks(seed, replay, upTo)
	turns := g.Turn
	dur := lead + float64(turns)*step + hold
	w := func(s ...string) {
		for _, x := range s {
			sb.WriteString(x)
		}
	}
	// names
	if nameA != "" || nameB != "" {
		w("<text x='", itoa(pad), "' y='36' font-size='22' font-weight='700' fill='", ColorA, "'>", esc(nameA), "</text>")
		w("<text x='", itoa(side/2), "' y='36' font-size='16' fill='#64748b' text-anchor='middle'>vs</text>")
		w("<text x='", itoa(side-pad), "' y='36' font-size='22' font-weight='700' fill='", ColorB, "' text-anchor='end'>", esc(nameB), "</text>")
	}
	w("<g transform='translate(", itoa(pad), " ", itoa(top), ")'>")
	w("<rect width='", itoa(Width*cell), "' height='", itoa(Height*cell), "' fill='url(#grid)' stroke='#2b3a66' stroke-width='2' rx='4'/>")
	// walls
	for y := 0; y < Height; y++ {
		for x := 0; x < Width; x++ {
			if g.Cells[y*Width+x] == 3 {
				w("<rect x='", itoa(x*cell+3), "' y='", itoa(y*cell+3), "' width='", itoa(cell-6), "' height='", itoa(cell-6), "' rx='6' fill='#334155' stroke='#475569' stroke-width='2'/>")
			}
		}
	}
	colors := [2]string{ColorA, ColorB}
	for s := 0; s < 2; s++ {
		pts := t[s].pts
		segs := len(pts) - 1
		end := (lead + float64(segs)*step) / dur
		if segs > 0 {
			var d strings.Builder
			for i, p := range pts {
				if i == 0 {
					d.WriteString("M")
				} else {
					d.WriteString(" L")
				}
				d.WriteString(itoa(center(p[0])) + " " + itoa(center(p[1])))
			}
			length := itoa(segs * cell)
			w("<path d='", d.String(), "' fill='none' stroke='", colors[s], "' stroke-width='14' stroke-linecap='round' stroke-linejoin='round' opacity='0.9' filter='url(#glow)'")
			if animate {
				w(" stroke-dasharray='", length, " ", length, "'><animate attributeName='stroke-dashoffset' dur='", ftoa(dur), "s' repeatCount='indefinite' values='", length, ";", length, ";0;0' keyTimes='0;", ftoa(lead/dur), ";", ftoa(end), ";1'/></path>")
			} else {
				w("/>")
			}
		}
		// head
		last := pts[len(pts)-1]
		w("<circle r='11' fill='#f8fafc' stroke='", colors[s], "' stroke-width='5' filter='url(#glow)' cx='", itoa(center(last[0])), "' cy='", itoa(center(last[1])), "'>")
		if animate && segs > 0 {
			var xs, ys, kt strings.Builder
			xs.WriteString(itoa(center(pts[0][0])))
			ys.WriteString(itoa(center(pts[0][1])))
			kt.WriteString("0")
			for i, p := range pts {
				xs.WriteString(";" + itoa(center(p[0])))
				ys.WriteString(";" + itoa(center(p[1])))
				kt.WriteString(";" + ftoa((lead+float64(i)*step)/dur))
			}
			xs.WriteString(";" + itoa(center(last[0])))
			ys.WriteString(";" + itoa(center(last[1])))
			kt.WriteString(";1")
			w("<animate attributeName='cx' dur='", ftoa(dur), "s' repeatCount='indefinite' values='", xs.String(), "' keyTimes='", kt.String(), "'/>")
			w("<animate attributeName='cy' dur='", ftoa(dur), "s' repeatCount='indefinite' values='", ys.String(), "' keyTimes='", kt.String(), "'/>")
		}
		w("</circle>")
	}
	// crashes, drawn half a cell towards where the bot tried to go
	for s := 0; s < 2; s++ {
		if !t[s].crashed {
			continue
		}
		p := t[s].pts[len(t[s].pts)-1]
		cx, cy := center(p[0]), center(p[1])
		if t[s].tried >= Up && t[s].tried <= Left {
			dx, dy := t[s].tried.Delta()
			cx += dx * cell / 2
			cy += dy * cell / 2
		}
		w("<g transform='translate(", itoa(cx), " ", itoa(cy), ")'>")
		w("<polygon points='0,-20 5,-7 19,-11 9,0 19,11 5,7 0,20 -5,7 -19,11 -9,0 -19,-11 -5,-7' fill='#fde047' stroke='#ef4444' stroke-width='3' stroke-linejoin='round' filter='url(#glow)'")
		if animate {
			at := (lead + float64(turns)*step) / dur
			w(" opacity='0'><animate attributeName='opacity' dur='", ftoa(dur), "s' repeatCount='indefinite' values='0;0;1;1' keyTimes='0;", ftoa(at), ";", ftoa(at+0.01), ";1'/></polygon>")
		} else {
			w("/>")
		}
		w("</g>")
	}
	w("</g>")
}

// SVGDataURI wraps SVG output as a data URI for a markdown image.
func SVGDataURI(svg string) string {
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg))
}

func center(i int) int { return i*cell + cell/2 }

func itoa(i int) string { return strconv.Itoa(i) }

// ftoa writes a non-negative number with up to four decimals.
func ftoa(f float64) string {
	n := int(f*10000 + 0.5)
	s := strconv.Itoa(n / 10000)
	frac := n % 10000
	if frac == 0 {
		return s
	}
	fs := strconv.Itoa(frac)
	for len(fs) < 4 {
		fs = "0" + fs
	}
	return s + "." + strings.TrimRight(fs, "0")
}

// esc escapes text for use inside SVG.
func esc(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	return strings.ReplaceAll(s, "'", "&apos;")
}
