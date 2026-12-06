package tavern

// svg.gno draws the village as the game shows it: the scenery comes
// pre-drawn from the game's own sprites (scene.gno); the chain adds each held
// lot's soil, flag and crop, and the dividend pool's gold.

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// HatColors are the five gnome hat colours. A plot owner's colour comes from
// their address, so the same player looks the same everywhere. The web app
// uses the same list and the same rule.
var HatColors = []string{"#d6453d", "#5fa83a", "#3d6fd6", "#8a4fd6", "#2fb3a6"}

// HatIndex picks an owner's hat colour: the sum of the address bytes, mod 5.
func HatIndex(a address) int {
	s := a.String()
	sum := 0
	for i := 0; i < len(s); i++ {
		sum += int(s[i])
	}
	return sum % len(HatColors)
}

// growthStage matches the game: bare, sprout, shrub, bloom, golden.
func growthStage(tends int) int {
	switch {
	case tends <= 0:
		return 0
	case tends < 3:
		return 1
	case tends < 10:
		return 2
	case tends < 30:
		return 3
	}
	return 4
}

// wilted: tended once, then left alone for more than a tax period.
func wilted(p *Plot, h int64) bool {
	return p.Tends > 0 && h-p.LastTend > PeriodBlocks
}

// The SVG is a percent-encoded data URI. Everything written here is already
// encoded: %3C is <, %3E is >, %23 is #, %20 is a space.
func useAt(b *strings.Builder, id, x, y string) {
	b.WriteString("%3Cuse%20href='%23")
	b.WriteString(id)
	b.WriteString("'%20x='")
	b.WriteString(x)
	b.WriteString("'%20y='")
	b.WriteString(y)
	b.WriteString("'/%3E")
}

// villageSVG draws the whole village, or zooms on one lot when focus >= 0.
func villageSVG(focus int) string {
	h := runtime.ChainHeight()
	vx, vy, vw, vh := sceneMinX, sceneMinY, sceneW, sceneH
	cell, zoom := 8, 1
	if focus >= 0 {
		_, cx, cy := lotAt(focus%Size, focus/Size)
		vw, vh = 512, 320
		vx, vy = cx+32-vw/2, cy-vh/2-10
		cell, zoom = 4, 2
	}
	var b strings.Builder
	b.WriteString("data:image/svg+xml;charset=utf-8,%3Csvg%20xmlns='http://www.w3.org/2000/svg'%20viewBox='")
	b.WriteString(strconv.Itoa(vx) + "%20" + strconv.Itoa(vy) + "%20" + strconv.Itoa(vw) + "%20" + strconv.Itoa(vh))
	b.WriteString("'%20width='")
	b.WriteString(strconv.Itoa(vw * zoom))
	b.WriteString("'%20height='")
	b.WriteString(strconv.Itoa(vh * zoom))
	b.WriteString("'%20shape-rendering='crispEdges'%3E")
	b.WriteString(sceneHead)
	b.WriteString(sceneSky)
	b.WriteString(sceneGround)
	for k := 0; k < sceneBandCount; k++ {
		b.WriteString(sceneBand(k))
		for i := 0; i < NumPlots; i++ {
			lk, lx, ly := lotAt(i%Size, i/Size)
			if lk != k {
				continue
			}
			x, y := strconv.Itoa(lx), strconv.Itoa(ly)
			if p := wd.plots[i]; p != nil {
				useAt(&b, "s"+strconv.Itoa(HatIndex(p.Owner)), x, y)
				if st := growthStage(p.Tends); st > 0 {
					w := "0"
					if wilted(p, h) {
						w = "1"
					}
					useAt(&b, "c"+strconv.Itoa(st)+w, x, y)
				}
			}
			if i == focus {
				useAt(&b, "f", x, y)
			}
		}
	}
	b.WriteString(sceneTailA)
	useAt(&b, "p"+strconv.Itoa(poolLevel(wd.totalTax+wd.totalFees)), poolX, poolY)
	b.WriteString(sceneTailB)
	frame(&b, vx, vy, vw, vh, cell)
	b.WriteString("%3C/svg%3E")
	return b.String()
}

// frame draws the game's stepped oak board frame inside the picture's edge:
// a frame-black outline with notched corners, an amber top plank, lit and
// shaded side planks, and a dark inner step.
func frame(b *strings.Builder, x, y, w, h, c int) {
	r := func(fill string, rx, ry, rw, rh int) {
		b.WriteString("%3Crect%20fill='%23" + fill + "'%20x='" + strconv.Itoa(rx) + "'%20y='" + strconv.Itoa(ry) +
			"'%20width='" + strconv.Itoa(rw) + "'%20height='" + strconv.Itoa(rh) + "'/%3E")
	}
	// the notches show the page behind, so fill them with the sky's top colour
	r("0b0f22", x, y, c, c)
	r("0b0f22", x+w-c, y, c, c)
	r("1b2142", x, y+h-c, c, c)
	r("1b2142", x+w-c, y+h-c, c, c)
	r("1a110b", x+c, y, w-2*c, c)
	r("1a110b", x+c, y+h-c, w-2*c, c)
	r("1a110b", x, y+c, c, h-2*c)
	r("1a110b", x+w-c, y+c, c, h-2*c)
	r("1a110b", x+c, y+c, c, c)
	r("1a110b", x+w-2*c, y+c, c, c)
	r("1a110b", x+c, y+h-2*c, c, c)
	r("1a110b", x+w-2*c, y+h-2*c, c, c)
	r("ffb547", x+2*c, y+c, w-4*c, c)
	r("432d1b", x+2*c, y+h-2*c, w-4*c, c)
	r("7a5636", x+c, y+2*c, c, h-4*c)
	r("5a3f27", x+w-2*c, y+2*c, c, h-4*c)
	r("1f150d", x+2*c, y+2*c, w-4*c, c)
	r("1f150d", x+2*c, y+h-3*c, w-4*c, c)
	r("1f150d", x+2*c, y+3*c, c, h-6*c)
	r("1f150d", x+w-3*c, y+3*c, c, h-6*c)
}

func villageImage() string {
	return "![The village at night: the tavern square below, 144 lots in nine blocks above. A held lot shows tilled soil, its owner's flag and a crop that grows as it is tended.](" +
		villageSVG(-1) + ")"
}

func lotImage(i int) string {
	return "![This lot, outlined in amber, in its block of the village.](" + villageSVG(i) + ")"
}
