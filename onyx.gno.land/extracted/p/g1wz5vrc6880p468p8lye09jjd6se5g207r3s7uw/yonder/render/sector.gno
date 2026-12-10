package render

import (
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

const cellPx = Size / 16 // 40 px per cell; cosmos.SectorSize is 16

// starDot is the drawn radius of a star of each class on the sector map.
var starDot = [7]int64{9, 8, 6, 5, 5, 4, 3}

// SectorSystems generates every system of sector (sx, sy) once, so a page can
// pass the same slice to SectorSVG and to its own table.
func SectorSystems(sx, sy int64) []cosmos.System {
	coords := cosmos.SectorSystems(sx, sy)
	out := make([]cosmos.System, 0, len(coords))
	for _, c := range coords {
		s, _ := cosmos.SystemAt(c.X, c.Y)
		out = append(out, s)
	}
	return out
}

// SectorSVG draws sector (sx, sy), whose systems come from SectorSystems, as a
// star chart, north up, in the style of the system scene: nebulae, glowing
// stars coloured by class, a tiny turning orrery around each star (one dot
// per planet), and a pulsing green ring where a world is habitable. Each
// star is nudged inside its cell by a fixed amount so the chart looks like a
// sky, not a grid.
func SectorSVG(sx, sy int64, systems []cosmos.System) string {
	out := svgOpen + phone(640) + sceneDefs + `%3Crect width='640' height='640' fill='%2303040b'/%3E`
	out += nebulae(sx*7919, sy*104729, 640, 640, 3) + farStars(sx*7919, sy*104729, 640, 640, 80)

	// Faint dashed grid every 4 cells.
	for i := int64(4); i < 16; i += 4 {
		p := n(i * cellPx)
		out += `%3Cpath stroke='%2330405e' stroke-dasharray='2 6' d='M` + p + ` 0V640M0 ` + p + `H640'/%3E`
	}

	labels := ""
	for _, s := range systems {
		cx, cy := cellCenter(s.X, s.Y)
		xs, ys := n(cx), n(cy)
		cls := int64(s.Star.Class)
		d := starDot[s.Star.Class] + 1
		if s.Star.Class <= cosmos.ClassA {
			out += `%3Ccircle cx='` + xs + `' cy='` + ys + `' r='` + n(d*8) + `' fill='url(%23c` + n(cls) + `)' opacity='.45'/%3E` + flare(cx, cy, d*5)
		}
		out += `%3Ccircle cx='` + xs + `' cy='` + ys + `' r='` + n(d*4) + `' fill='url(%23c` + n(cls) + `)'/%3E`
		out += `%3Ccircle cx='` + xs + `' cy='` + ys + `' r='` + n(d) + `' fill='url(%23s` + n(cls) + `)'/%3E`

		// A tiny orrery: one dot per planet on a ring, slowly turning.
		if k := int64(len(s.Planets)); k > 0 {
			or := d + 6
			out += `%3Ccircle cx='` + xs + `' cy='` + ys + `' r='` + n(or) + `' fill='none' stroke='%238aa0c8' stroke-opacity='.25'/%3E%3Cg%3E`
			for i, p := range s.Planets {
				deg := int64(i)*360/k + int64(cosmos.Noise(s.X, s.Y, 760)%360)
				out += `%3Ccircle cx='` + n(cx+or*cosmos.Cos(deg)/10000) + `' cy='` + n(cy-or*cosmos.Sin(deg)/10000) + `' r='1.4' fill='` + planetBase[p.Type] + `'/%3E`
			}
			out += `%3CanimateTransform attributeName='transform' type='rotate' from='360 ` + xs + ` ` + ys + `' to='0 ` + xs + ` ` + ys + `' dur='` + n(20+int64(cosmos.Noise(s.X, s.Y, 761)%40)) + `s' repeatCount='indefinite'/%3E%3C/g%3E`
		}
		for _, p := range s.Planets {
			if p.Habitable() {
				out += `%3Ccircle cx='` + xs + `' cy='` + ys + `' r='` + n(d+11) + `' fill='none' stroke='%233ddc84' stroke-width='1.5'%3E%3Canimate attributeName='opacity' values='.35;1;.35' dur='3s' repeatCount='indefinite'/%3E%3C/circle%3E`
				break
			}
		}
		labels += otext(cx, cy+d+21, "11", "%23aab4c8", "sans-serif", "middle", s.Name)
	}
	out += cls("m", labels) // star names: too crowded on a phone, where the table lists them

	x0, y0 := sx*cosmos.SectorSize, sy*cosmos.SectorSize
	out += `%3Crect width='640' height='640' fill='url(%23vig)'/%3E`
	out += cls("t", otext(16, 34, "20", "%23eef1f8", "Georgia,serif", "start", "Sector "+n(sx)+", "+n(sy)))
	out += cls("s", otext(16, 58, "12", "%238a93a8", "monospace", "start", n(int64(len(systems)))+" stars"))
	out += cls("m", otext(8, 630, "12", "%235d6a85", "monospace", "start", "("+n(x0)+", "+n(y0)+")"))
	out += cls("s", otext(628, 30, "12", "%238a93a8", "monospace", "end", "N ↑"))
	out += cls("m", otext(628, 48, "12", "%235d6a85", "monospace", "end", "("+n(x0+15)+", "+n(y0+15)+")"))
	return out + `%3C/svg%3E`
}

// cellCenter returns the pixel position of a star in its sector map: the
// cell centre (north up) plus a fixed nudge of up to ±10 px.
func cellCenter(x, y int64) (int64, int64) {
	col := floorMod(x)
	row := 15 - floorMod(y)
	v := cosmos.Noise(x, y, 999)
	jx := int64(v%21) - 10
	jy := int64((v>>8)%21) - 10
	return col*cellPx + cellPx/2 + jx, row*cellPx + cellPx/2 + jy
}

// floorMod returns v mod 16 in 0..15, also for negative v.
func floorMod(v int64) int64 {
	m := v % cosmos.SectorSize
	if m < 0 {
		m += cosmos.SectorSize
	}
	return m
}
