package tharaasu

import (
	"encoding/base64"
	"strconv"

	"gno.land/p/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/unitprice/v0"
	"gno.land/p/nt/svg/v0"
)

// sin and cos of 0..20 degrees, times 1000: enough to tilt a beam without floats.
var (
	sin1000 = []int{0, 17, 35, 52, 70, 87, 105, 122, 139, 156, 174, 191, 208, 225, 242, 259, 276, 292, 309, 326, 342}
	cos1000 = []int{1000, 1000, 999, 999, 998, 996, 995, 993, 990, 988, 985, 982, 978, 974, 970, 966, 961, 956, 951, 946, 940}
)

// Scale draws a weighing scale for a verdict. The dearer side per unit sinks:
// the big pack's pan (right) drops for a trap, the small pack's for a fair deal.
// The tilt grows with the gap, from 3 to 20 degrees.
func Scale(v unitprice.Verdict) string {
	const w, h, cx, cy, arm = 320, 170, 160, 40, 110
	deg := 3
	color := "#059669"
	if v.IsTrap() {
		deg = 3 + int(v.ExtraBps/150)
		color = "#dc2626"
		if v.Kind == unitprice.Promo {
			color = "#d97706"
		}
	} else if gap := fairGapBps(v); gap > 0 {
		deg = -(3 + int(gap/150))
	}
	if deg > 20 {
		deg = 20
	}
	if deg < -20 {
		deg = -20
	}
	a := deg
	if a < 0 {
		a = -a
	}
	dx, dy := arm*cos1000[a]/1000, arm*sin1000[a]/1000
	if deg < 0 {
		dy = -dy
	}
	lx, ly := cx-dx, cy-dy // left end (small pack)
	rx, ry := cx+dx, cy+dy // right end (big pack)

	c := svg.NewCanvas(w, h).WithViewBox(0, 0, w, h)
	c.AddStyle("text", "font:13px sans-serif;text-anchor:middle")
	ink := "#8a8f98"
	c.Append(
		&svg.Polygon{Points: "140,160 180,160 160,130", Fill: ink},
		&svg.Rectangle{X: 157, Y: cy, Width: 6, Height: 92, Fill: ink},
		line(lx, ly, rx, ry, color, "4"),
		&svg.Circle{CX: cx, CY: cy, R: 6, Fill: color},
	)
	for _, end := range [][3]int{{lx, ly, 0}, {rx, ry, 1}} {
		x, y := end[0], end[1]
		c.Append(
			line(x, y, x-26, y+46, ink, "1"),
			line(x, y, x+26, y+46, ink, "1"),
			&svg.Path{D: "M" + itoa(x-34) + " " + itoa(y+46) + " Q" + itoa(x) + " " + itoa(y+70) + " " + itoa(x+34) + " " + itoa(y+46) + " Z", Fill: ink},
		)
		label := sizeText(v.Small.Size, v.Small.Unit)
		if end[2] == 1 {
			label = sizeText(v.Big.Size, v.Big.Unit)
		}
		c.Append(svg.NewText(x, y+88, label, ink))
	}
	alt := "scale: " + kindLabel(v.Kind)
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(c.String())) + ")"
}

// fairGapBps is how much cheaper per unit the big pack is, in basis points.
func fairGapBps(v unitprice.Verdict) int64 {
	s, b := v.Small, v.Big
	cheapBig := b.Price * s.Size
	if cheapBig == 0 {
		return 0
	}
	return s.Price*b.Size*10000/cheapBig - 10000
}

func line(x1, y1, x2, y2 int, color, width string) *svg.Path {
	p := svg.NewPath("M"+itoa(x1)+" "+itoa(y1)+" L"+itoa(x2)+" "+itoa(y2), "none")
	p.Attr.Stroke = color
	p.Attr.StrokeWidth = width
	return p
}

func itoa(n int) string { return strconv.Itoa(n) }
