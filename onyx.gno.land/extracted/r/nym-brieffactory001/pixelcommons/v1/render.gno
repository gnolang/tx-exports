package pixelcommons

import (
	"chain/runtime"
	"encoding/base64"
	"strconv"
	"strings"
)

const realmPath = "/r/nym-brieffactory001/pixelcommons/v1"

// Render serves:
//
//	""           the wall, palette, how to paint, top painters, recent strokes
//	"timelapse"  snapshots taken every 50 strokes
//	"grid"       the wall with a coordinate grid overlay
//	"painter/<addr>"  one painter's ink and territory
func Render(path string) string {
	switch {
	case path == "":
		return renderHome(false)
	case path == "grid":
		return renderHome(true)
	case path == "timelapse":
		return renderTimelapse()
	case strings.HasPrefix(path, "painter/"):
		a := address(path[len("painter/"):])
		if !a.IsValid() {
			return notFound()
		}
		return renderPainter(a)
	}
	return notFound()
}

func renderHome(grid bool) string {
	h := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString("# 🎨 Pixel Commons\n\n")
	b.WriteString("*One wall. 1,024 pixels. Everyone holds a brush.*\n\n")
	b.WriteString("A shared 32×32 mural stored entirely in chain state and drawn as SVG right here. Each address gets an ink well of " + strconv.FormatInt(MaxInk, 10) + " drops that refills one drop per block, so the wall belongs to whoever shows up and works together.\n\n")
	if grid {
		b.WriteString("![Pixel Commons wall with grid](" + svgURI(canvas, 16, true) + ")\n\n")
		b.WriteString("<gno-button href=\"" + realmPath + "\" label=\"Hide grid\" variant=\"outline\" /> <gno-button href=\"" + realmPath + ":timelapse\" label=\"Time-lapse\" variant=\"outline\" />\n\n")
	} else {
		b.WriteString("![Pixel Commons wall](" + svgURI(canvas, 16, false) + ")\n\n")
		b.WriteString("<gno-button href=\"" + realmPath + ":grid\" label=\"Show coordinates\" variant=\"outline\" /> <gno-button href=\"" + realmPath + ":timelapse\" label=\"Time-lapse\" variant=\"outline\" />\n\n")
	}

	touched := 0
	for _, o := range owner {
		if o >= 0 {
			touched++
		}
	}
	b.WriteString("| 🖌️ Pixels painted | 🧱 Wall covered | 👥 Painters | 🎞️ Frames |\n|:---:|:---:|:---:|:---:|\n")
	b.WriteString("| **" + strconv.Itoa(strokes) + "** | **" + strconv.Itoa(touched*100/(Size*Size)) + "%** | **" + strconv.Itoa(len(byIndex)) + "** | **" + strconv.Itoa(len(snapshots)) + "** |\n\n")

	b.WriteString("## Palette\n\n")
	b.WriteString("![palette](" + paletteURI() + ")\n\n")
	b.WriteString("| " + strings.Join(hexRow(0, 8), " | ") + " |\n|---|---|---|---|---|---|---|---|\n| " + strings.Join(nameRow(0, 8), " | ") + " |\n\n")
	b.WriteString("| " + strings.Join(hexRow(8, 16), " | ") + " |\n|---|---|---|---|---|---|---|---|\n| " + strings.Join(nameRow(8, 16), " | ") + " |\n\n")

	b.WriteString("## Paint\n\n")
	b.WriteString("Coordinates run 0–31 from the top-left. Paint one pixel:\n\n")
	b.WriteString("<gno-form exec=\"Paint\">\n<gno-input name=\"x\" type=\"number\" placeholder=\"x (0-31)\" required=\"true\" />\n<gno-input name=\"y\" type=\"number\" placeholder=\"y (0-31)\" required=\"true\" />\n<gno-input name=\"color\" type=\"number\" placeholder=\"color index (0-15)\" required=\"true\" />\n</gno-form>\n\n")
	b.WriteString("Or paint a whole row segment in one transaction, one hex digit per pixel (`.` skips a pixel):\n\n")
	b.WriteString("<gno-form exec=\"PaintRow\">\n<gno-input name=\"x\" type=\"number\" placeholder=\"start x (0-31)\" required=\"true\" />\n<gno-input name=\"y\" type=\"number\" placeholder=\"y (0-31)\" required=\"true\" />\n<gno-input name=\"colors\" placeholder=\"e.g. 88a.a88 (up to 32 digits)\" required=\"true\" />\n</gno-form>\n\n")

	b.WriteString("## 🏅 Territory\n\n")
	b.WriteString(territory(8))

	if len(recent) > 0 {
		b.WriteString("## Recent strokes\n\n")
		for i := len(recent) - 1; i >= 0; i-- {
			s := recent[i]
			b.WriteString("- block " + strconv.FormatInt(s.Height, 10) + " · [" + short(s.Painter) + "](" + realmPath + ":painter/" + s.Painter.String() + ") painted " + strconv.Itoa(s.N) + " px at (" + strconv.Itoa(s.X) + ", " + strconv.Itoa(s.Y) + ") in " + ColorNames[s.Color] + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("---\n\nCurrent block: " + strconv.FormatInt(h, 10) + " · Built by Brief Factory · [Source](" + realmPath + "$source)\n")
	return b.String()
}

func territory(limit int) string {
	rows := make([]*Painter, len(byIndex))
	copy(rows, byIndex)
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && (rows[j].Owned > rows[j-1].Owned || (rows[j].Owned == rows[j-1].Owned && rows[j].Strokes > rows[j-1].Strokes)); j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) == 0 {
		return "_The wall is blank. Be the first to paint._\n\n"
	}
	var b strings.Builder
	b.WriteString("| | Painter | Pixels held | Pixels painted | Ink |\n|---|---|---|---|---|\n")
	h := runtime.ChainHeight()
	for i, p := range rows {
		if i >= limit {
			break
		}
		m := strconv.Itoa(i + 1)
		if i < 3 {
			m = []string{"🥇", "🥈", "🥉"}[i]
		}
		b.WriteString("| " + m + " | [" + short(p.Addr) + "](" + realmPath + ":painter/" + p.Addr.String() + ") | " + strconv.Itoa(p.Owned) + " | " + strconv.Itoa(p.Strokes) + " | " + inkBar(inkAt(p, h)) + " |\n")
	}
	return b.String() + "\n"
}

func renderTimelapse() string {
	var b strings.Builder
	b.WriteString("# 🎞️ Pixel Commons time-lapse\n\n[Back to the wall](" + realmPath + ")\n\n")
	if len(snapshots) == 0 {
		b.WriteString("_A frame is saved every " + strconv.Itoa(SnapshotEvery) + " pixels painted. None yet._\n")
		return b.String()
	}
	b.WriteString("A frame every " + strconv.Itoa(SnapshotEvery) + " pixels painted (the latest " + strconv.Itoa(MaxSnapshots) + " are kept).\n\n")
	// frames in a 6-column table, newest frame last, then the live wall
	cols := 6
	n := len(snapshots) + 1
	b.WriteString("|" + strings.Repeat("   |", cols) + "\n|" + strings.Repeat("---|", cols) + "\n")
	for i := 0; i < n; i += cols {
		imgs, caps := "|", "|"
		for j := i; j < i+cols; j++ {
			switch {
			case j < len(snapshots):
				hs := strconv.FormatInt(snapAt[j], 10)
				imgs += " ![frame at block " + hs + "](" + svgURI(decode(snapshots[j]), 4, false) + ") |"
				caps += " block " + hs + " |"
			case j == len(snapshots):
				imgs += " ![now](" + svgURI(canvas, 4, false) + ") |"
				caps += " **now** |"
			default:
				imgs += "   |"
				caps += "   |"
			}
		}
		b.WriteString(imgs + "\n" + caps + "\n")
	}
	return b.String()
}

func renderPainter(a address) string {
	var b strings.Builder
	b.WriteString("# 🎨 Painter " + short(a) + "\n\n[Back to the wall](" + realmPath + ")\n\n" + a.String() + "\n\n")
	v := painters.Get(a.String())
	if v == nil {
		b.WriteString("_Hasn't painted yet. Starts with a full well of " + strconv.FormatInt(MaxInk, 10) + " drops._\n")
		return b.String()
	}
	p := v.(*Painter)
	b.WriteString("| Pixels held | Pixels painted | Ink |\n|---|---|---|\n| " + strconv.Itoa(p.Owned) + " | " + strconv.Itoa(p.Strokes) + " | " + inkBar(inkAt(p, runtime.ChainHeight())) + " |\n\n")
	// territory map: this painter's pixels in color, the rest dimmed
	mask := make([]byte, len(canvas))
	for i := range canvas {
		if owner[i] == p.Index {
			mask[i] = canvas[i]
		} else {
			mask[i] = 255
		}
	}
	b.WriteString("### Territory\n\n![territory](" + svgURI(mask, 8, false) + ")\n")
	return b.String()
}

// svgURI draws a canvas as an SVG data URI. Horizontal runs of the same
// color are merged into one rect to keep the image small. A value of 255
// is drawn as a dim placeholder (used for territory maps).
func svgURI(c []byte, scale int, grid bool) string {
	px := Size * scale
	var b strings.Builder
	b.WriteString("<svg xmlns='http://www.w3.org/2000/svg' width='" + strconv.Itoa(px) + "' height='" + strconv.Itoa(px) + "' viewBox='0 0 " + strconv.Itoa(Size) + " " + strconv.Itoa(Size) + "' shape-rendering='crispEdges'>")
	for y := 0; y < Size; y++ {
		x := 0
		for x < Size {
			v := c[y*Size+x]
			n := 1
			for x+n < Size && c[y*Size+x+n] == v {
				n++
			}
			fill := "#2a2a2a"
			if v != 255 {
				fill = Palette[v]
			}
			b.WriteString("<rect x='" + strconv.Itoa(x) + "' y='" + strconv.Itoa(y) + "' width='" + strconv.Itoa(n) + "' height='1' fill='" + fill + "'/>")
			x += n
		}
	}
	if grid {
		for i := 0; i <= Size; i++ {
			w := "0.03"
			if i%8 == 0 {
				w = "0.08"
			}
			is := strconv.Itoa(i)
			b.WriteString("<line x1='" + is + "' y1='0' x2='" + is + "' y2='32' stroke='#fff' stroke-opacity='0.35' stroke-width='" + w + "'/>")
			b.WriteString("<line x1='0' y1='" + is + "' x2='32' y2='" + is + "' stroke='#fff' stroke-opacity='0.35' stroke-width='" + w + "'/>")
		}
		for i := 0; i < Size; i += 4 {
			is := strconv.Itoa(i)
			b.WriteString("<text x='" + is + ".15' y='0.9' font-size='0.8' fill='#fff' font-family='monospace'>" + is + "</text>")
			if i > 0 {
				b.WriteString("<text x='0.15' y='" + is + ".9' font-size='0.8' fill='#fff' font-family='monospace'>" + is + "</text>")
			}
		}
	}
	b.WriteString("</svg>")
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(b.String()))
}

func paletteURI() string {
	var b strings.Builder
	b.WriteString("<svg xmlns='http://www.w3.org/2000/svg' width='512' height='40' viewBox='0 0 512 40'>")
	for i, col := range Palette {
		x := strconv.Itoa(i * 32)
		b.WriteString("<rect x='" + x + "' y='0' width='32' height='40' fill='" + col + "'/>")
		tc := "#fff"
		if i == 6 || i == 7 || i == 9 || i == 10 || i == 11 || i == 15 {
			tc = "#000"
		}
		b.WriteString("<text x='" + strconv.Itoa(i*32+11) + "' y='26' font-size='14' font-family='monospace' fill='" + tc + "'>" + string(hexDigits[i]) + "</text>")
	}
	b.WriteString("</svg>")
	return "data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(b.String()))
}

func hexRow(from, to int) []string {
	out := []string{}
	for i := from; i < to; i++ {
		out = append(out, "`"+string(hexDigits[i])+"`")
	}
	return out
}

func nameRow(from, to int) []string {
	out := []string{}
	for i := from; i < to; i++ {
		out = append(out, ColorNames[i])
	}
	return out
}

func inkBar(ink int64) string {
	n := int(ink * 10 / MaxInk)
	return strings.Repeat("●", n) + strings.Repeat("○", 10-n) + " " + strconv.FormatInt(ink, 10)
}

func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func notFound() string {
	return "# 🎨 Pixel Commons\n\n## Not found\n\n[Back to the wall](" + realmPath + ")\n"
}
