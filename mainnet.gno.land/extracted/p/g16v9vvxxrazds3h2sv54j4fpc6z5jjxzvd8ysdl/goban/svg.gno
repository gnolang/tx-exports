package goban

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// Marker overlays an optional annotation on a board intersection.
type Marker struct {
	Point Point
	Label string
	Kind  string // "circle", "triangle", "square", "cross", or "text"
}

// SVGOptions configures board SVG rendering.
type SVGOptions struct {
	ShowCoords bool
	Dead       []Point
	Territory  []Stone
	Markers    []Marker
	CellSize   int // pixel spacing between grid lines (0 defaults to 34 for 9x9, 28 for 13x13, 24 for 19x19)
}

// RenderSVGMarkdown returns a Markdown image embedding the SVG as a base64 data URI,
// compatible with gnoweb's AllowSvgDataImage policy.
func RenderSVGMarkdown(b *Board, alt string, opts SVGOptions) string {
	raw := RenderSVG(b, opts)
	encoded := base64.StdEncoding.EncodeToString([]byte(raw))
	if alt == "" {
		alt = "Go board"
	}
	return "![" + alt + "](data:image/svg+xml;base64," + encoded + ")"
}

func writeInt(sb *strings.Builder, v int) {
	if v < 0 {
		sb.WriteByte('-')
		v = -v
	}
	if v < 10 {
		sb.WriteByte(byte('0' + v))
		return
	}
	if v < 100 {
		sb.WriteByte(byte('0' + v/10))
		sb.WriteByte(byte('0' + v%10))
		return
	}
	var buf [12]byte
	i := len(buf)
	for v > 0 {
		i--
		buf[i] = byte('0' + v%10)
		v /= 10
	}
	sb.Write(buf[i:])
}

// RenderSVG renders the board position as a standalone SVG XML document.
func RenderSVG(b *Board, opts SVGOptions) string {
	cell := opts.CellSize
	if cell <= 0 {
		switch b.Size {
		case 9:
			cell = 38
		case 13:
			cell = 30
		default:
			cell = 24
		}
	}

	margin := cell
	if opts.ShowCoords {
		margin = cell + 14
	}
	gridSpan := (b.Size - 1) * cell
	total := margin*2 + gridSpan
	stoneR := (cell * 45) / 100
	if stoneR < 6 {
		stoneR = 6
	}

	deadMap := make([]bool, b.Size*b.Size)
	for _, dp := range opts.Dead {
		if dp.IsValid(b.Size) {
			deadMap[dp.Y*b.Size+dp.X] = true
		}
	}

	var sb strings.Builder
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="`)
	writeInt(&sb, total)
	sb.WriteString(`" height="`)
	writeInt(&sb, total)
	sb.WriteString(`" viewBox="0 0 `)
	writeInt(&sb, total)
	sb.WriteByte(' ')
	writeInt(&sb, total)
	sb.WriteString(`">`)

	// Kaya wood board background & subtle border.
	sb.WriteString(`<rect x="0" y="0" width="`)
	writeInt(&sb, total)
	sb.WriteString(`" height="`)
	writeInt(&sb, total)
	sb.WriteString(`" rx="8" fill="#E4B872" stroke="#9E7232" stroke-width="2"/>`)

	// Grid lines.
	x0 := margin
	y0 := margin
	x1 := margin + gridSpan
	y1 := margin + gridSpan
	sb.WriteString(`<g stroke="#2C1D0D" stroke-width="1">`)
	for i := 0; i < b.Size; i++ {
		pos := margin + i*cell
		// Horizontal line.
		sb.WriteString(`<line x1="`)
		writeInt(&sb, x0)
		sb.WriteString(`" y1="`)
		writeInt(&sb, pos)
		sb.WriteString(`" x2="`)
		writeInt(&sb, x1)
		sb.WriteString(`" y2="`)
		writeInt(&sb, pos)
		if i == 0 || i == b.Size-1 {
			sb.WriteString(`" stroke-width="1.8"/>`)
		} else {
			sb.WriteString(`"/>`)
		}
		// Vertical line.
		sb.WriteString(`<line x1="`)
		writeInt(&sb, pos)
		sb.WriteString(`" y1="`)
		writeInt(&sb, y0)
		sb.WriteString(`" x2="`)
		writeInt(&sb, pos)
		sb.WriteString(`" y2="`)
		writeInt(&sb, y1)
		if i == 0 || i == b.Size-1 {
			sb.WriteString(`" stroke-width="1.8"/>`)
		} else {
			sb.WriteString(`"/>`)
		}
	}
	sb.WriteString(`</g>`)

	// Star points (hoshi).
	stars := StarPoints(b.Size)
	if len(stars) > 0 {
		sb.WriteString(`<g fill="#2C1D0D">`)
		for _, sp := range stars {
			cx := margin + sp.X*cell
			cy := margin + sp.Y*cell
			sb.WriteString(`<circle cx="`)
			writeInt(&sb, cx)
			sb.WriteString(`" cy="`)
			writeInt(&sb, cy)
			sb.WriteString(`" r="3"/>`)
		}
		sb.WriteString(`</g>`)
	}

	// Coordinate labels.
	if opts.ShowCoords {
		fontSize := 11
		if b.Size == 19 {
			fontSize = 10
		}
		sb.WriteString(`<g fill="#3E2A14" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="`)
		writeInt(&sb, fontSize)
		sb.WriteString(`" font-weight="600" text-anchor="middle" dominant-baseline="central">`)
		topY := margin / 2
		botY := total - margin/2
		leftX := margin / 2
		rightX := total - margin/2
		for i := 0; i < b.Size; i++ {
			col := ColLetters[i : i+1]
			cx := margin + i*cell
			sb.WriteString(`<text x="`)
			writeInt(&sb, cx)
			sb.WriteString(`" y="`)
			writeInt(&sb, topY)
			sb.WriteString(`">`)
			sb.WriteString(col)
			sb.WriteString(`</text><text x="`)
			writeInt(&sb, cx)
			sb.WriteString(`" y="`)
			writeInt(&sb, botY)
			sb.WriteString(`">`)
			sb.WriteString(col)
			sb.WriteString(`</text>`)

			cy := margin + i*cell
			sb.WriteString(`<text x="`)
			writeInt(&sb, leftX)
			sb.WriteString(`" y="`)
			writeInt(&sb, cy)
			sb.WriteString(`">`)
			writeInt(&sb, b.Size-i)
			sb.WriteString(`</text><text x="`)
			writeInt(&sb, rightX)
			sb.WriteString(`" y="`)
			writeInt(&sb, cy)
			sb.WriteString(`">`)
			writeInt(&sb, b.Size-i)
			sb.WriteString(`</text>`)
		}
		sb.WriteString(`</g>`)
	}

	// Ko marker.
	if b.KoPoint.IsValid(b.Size) {
		kx := margin + b.KoPoint.X*cell
		ky := margin + b.KoPoint.Y*cell
		ks := stoneR / 2
		if ks < 4 {
			ks = 4
		}
		sb.WriteString(`<rect x="`)
		writeInt(&sb, kx-ks)
		sb.WriteString(`" y="`)
		writeInt(&sb, ky-ks)
		sb.WriteString(`" width="`)
		writeInt(&sb, ks*2)
		sb.WriteString(`" height="`)
		writeInt(&sb, ks*2)
		sb.WriteString(`" fill="none" stroke="#B91C1C" stroke-width="2"/>`)
	}

	// Territory markers (if provided).
	if len(opts.Territory) == b.Size*b.Size {
		ts := stoneR / 3
		if ts < 3 {
			ts = 3
		}
		for y := 0; y < b.Size; y++ {
			for x := 0; x < b.Size; x++ {
				owner := opts.Territory[y*b.Size+x]
				if owner == Empty {
					continue
				}
				tx := margin + x*cell - ts
				ty := margin + y*cell - ts
				sb.WriteString(`<rect x="`)
				writeInt(&sb, tx)
				sb.WriteString(`" y="`)
				writeInt(&sb, ty)
				sb.WriteString(`" width="`)
				writeInt(&sb, ts*2)
				sb.WriteString(`" height="`)
				writeInt(&sb, ts*2)
				if owner == White {
					sb.WriteString(`" fill="#FAF8F2" stroke="#333333" stroke-width="1"/>`)
				} else {
					sb.WriteString(`" fill="#111111"/>`)
				}
			}
		}
	}

	// Black stones grouped for compact SVG output.
	sb.WriteString(`<g fill="#18181B" stroke="#09090B" stroke-width="1">`)
	for y := 0; y < b.Size; y++ {
		for x := 0; x < b.Size; x++ {
			idx := y*b.Size + x
			if b.Grid[idx] != Black {
				continue
			}
			sb.WriteString(`<circle cx="`)
			writeInt(&sb, margin+x*cell)
			sb.WriteString(`" cy="`)
			writeInt(&sb, margin+y*cell)
			sb.WriteString(`" r="`)
			writeInt(&sb, stoneR)
			if deadMap[idx] {
				sb.WriteString(`" opacity="0.45"/>`)
			} else {
				sb.WriteString(`"/>`)
			}
		}
	}
	sb.WriteString(`</g>`)

	// White stones grouped for compact SVG output.
	sb.WriteString(`<g fill="#FAF8F5" stroke="#52525B" stroke-width="1">`)
	for y := 0; y < b.Size; y++ {
		for x := 0; x < b.Size; x++ {
			idx := y*b.Size + x
			if b.Grid[idx] != White {
				continue
			}
			sb.WriteString(`<circle cx="`)
			writeInt(&sb, margin+x*cell)
			sb.WriteString(`" cy="`)
			writeInt(&sb, margin+y*cell)
			sb.WriteString(`" r="`)
			writeInt(&sb, stoneR)
			if deadMap[idx] {
				sb.WriteString(`" opacity="0.45"/>`)
			} else {
				sb.WriteString(`"/>`)
			}
		}
	}
	sb.WriteString(`</g>`)

	// Dead stone cross markers.
	if len(opts.Dead) > 0 {
		cr := stoneR / 2
		sb.WriteString(`<g stroke="#EF4444" stroke-width="2">`)
		for y := 0; y < b.Size; y++ {
			for x := 0; x < b.Size; x++ {
				idx := y*b.Size + x
				if !deadMap[idx] || b.Grid[idx] == Empty {
					continue
				}
				cx := margin + x*cell
				cy := margin + y*cell
				sb.WriteString(`<line x1="`)
				writeInt(&sb, cx-cr)
				sb.WriteString(`" y1="`)
				writeInt(&sb, cy-cr)
				sb.WriteString(`" x2="`)
				writeInt(&sb, cx+cr)
				sb.WriteString(`" y2="`)
				writeInt(&sb, cy+cr)
				sb.WriteString(`"/><line x1="`)
				writeInt(&sb, cx+cr)
				sb.WriteString(`" y1="`)
				writeInt(&sb, cy-cr)
				sb.WriteString(`" x2="`)
				writeInt(&sb, cx-cr)
				sb.WriteString(`" y2="`)
				writeInt(&sb, cy+cr)
				sb.WriteString(`"/>`)
			}
		}
		sb.WriteString(`</g>`)
	}

	// Last move ring indicator.
	if b.HasLastMove && !b.LastMove.Pass && b.LastMove.Point.IsValid(b.Size) {
		lx := margin + b.LastMove.Point.X*cell
		ly := margin + b.LastMove.Point.Y*cell
		ringR := stoneR / 2
		if ringR < 3 {
			ringR = 3
		}
		ringColor := "#18181B"
		if b.LastMove.Color == Black {
			ringColor = "#FAF8F5"
		}
		sb.WriteString(`<circle cx="`)
		writeInt(&sb, lx)
		sb.WriteString(`" cy="`)
		writeInt(&sb, ly)
		sb.WriteString(`" r="`)
		writeInt(&sb, ringR)
		sb.WriteString(`" fill="none" stroke="`)
		sb.WriteString(ringColor)
		sb.WriteString(`" stroke-width="2"/>`)
	}

	// Custom markers.
	for _, m := range opts.Markers {
		if !m.Point.IsValid(b.Size) {
			continue
		}
		mx := margin + m.Point.X*cell
		my := margin + m.Point.Y*cell
		stroke := "#DC2626"
		if b.At(m.Point.X, m.Point.Y) == Black {
			stroke = "#FBBF24"
		}
		switch m.Kind {
		case "triangle":
			d := stoneR / 2
			sb.WriteString(`<polygon points="`)
			writeInt(&sb, mx)
			sb.WriteByte(',')
			writeInt(&sb, my-d)
			sb.WriteByte(' ')
			writeInt(&sb, mx-d)
			sb.WriteByte(',')
			writeInt(&sb, my+d)
			sb.WriteByte(' ')
			writeInt(&sb, mx+d)
			sb.WriteByte(',')
			writeInt(&sb, my+d)
			sb.WriteString(`" fill="none" stroke="`)
			sb.WriteString(stroke)
			sb.WriteString(`" stroke-width="2"/>`)
		case "square":
			d := stoneR / 2
			sb.WriteString(`<rect x="`)
			writeInt(&sb, mx-d)
			sb.WriteString(`" y="`)
			writeInt(&sb, my-d)
			sb.WriteString(`" width="`)
			writeInt(&sb, d*2)
			sb.WriteString(`" height="`)
			writeInt(&sb, d*2)
			sb.WriteString(`" fill="none" stroke="`)
			sb.WriteString(stroke)
			sb.WriteString(`" stroke-width="2"/>`)
		case "text":
			sb.WriteString(`<text x="`)
			writeInt(&sb, mx)
			sb.WriteString(`" y="`)
			writeInt(&sb, my)
			sb.WriteString(`" fill="`)
			sb.WriteString(stroke)
			sb.WriteString(`" font-family="sans-serif" font-size="11" font-weight="700" text-anchor="middle" dominant-baseline="central">`)
			sb.WriteString(escapeXML(m.Label))
			sb.WriteString(`</text>`)
		default:
			r := stoneR / 2
			sb.WriteString(`<circle cx="`)
			writeInt(&sb, mx)
			sb.WriteString(`" cy="`)
			writeInt(&sb, my)
			sb.WriteString(`" r="`)
			writeInt(&sb, r)
			sb.WriteString(`" fill="none" stroke="`)
			sb.WriteString(stroke)
			sb.WriteString(`" stroke-width="2"/>`)
		}
	}

	sb.WriteString(`</svg>`)
	return sb.String()
}

func escapeXML(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, `"`, "&quot;")
	return s
}

// RenderASCII returns an ASCII diagram of the board with coordinates.
func RenderASCII(b *Board) string {
	var sb strings.Builder
	sb.WriteString("   ")
	for x := 0; x < b.Size; x++ {
		sb.WriteByte(ColLetters[x])
		if x+1 < b.Size {
			sb.WriteByte(' ')
		}
	}
	sb.WriteByte('\n')

	stars := StarPoints(b.Size)
	isStar := func(x, y int) bool {
		for _, sp := range stars {
			if sp.X == x && sp.Y == y {
				return true
			}
		}
		return false
	}

	for y := 0; y < b.Size; y++ {
		row := b.Size - y
		if row < 10 {
			sb.WriteByte(' ')
		}
		sb.WriteString(strconv.Itoa(row))
		sb.WriteByte(' ')
		for x := 0; x < b.Size; x++ {
			st := b.At(x, y)
			switch st {
			case Black:
				sb.WriteByte('X')
			case White:
				sb.WriteByte('O')
			default:
				if isStar(x, y) {
					sb.WriteByte('+')
				} else {
					sb.WriteByte('.')
				}
			}
			if x+1 < b.Size {
				sb.WriteByte(' ')
			}
		}
		sb.WriteByte(' ')
		sb.WriteString(strconv.Itoa(row))
		sb.WriteByte('\n')
	}

	sb.WriteString("   ")
	for x := 0; x < b.Size; x++ {
		sb.WriteByte(ColLetters[x])
		if x+1 < b.Size {
			sb.WriteByte(' ')
		}
	}
	sb.WriteByte('\n')
	return sb.String()
}
