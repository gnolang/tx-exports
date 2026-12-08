package hearthstead

import (
	"strings"
	"time"
)

// The minimap shows the whole world, one cell per 2x2 tiles, with buildings
// and villagers as dots and the current view as a frame.
const mmStep = 2

func minimapSVG(cx, cy int) string {
	mmColors := [numTerrain]string{
		TGrass: "#7ec850", TForest: "#2f7d32", TMountain: "#8a8f96",
		TWater: "#2b6cb0", TSand: "#e8d59a", TFlowers: "#9bd46a",
	}
	const cells = WorldW / mmStep
	var sb strings.Builder
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="384" height="384" viewBox="0 0 64 64" shape-rendering="crispEdges">`)

	// Precompute the 4 small lattice tables once for the entire 128x128 world
	// (9x9 + 17x17 + 5x5 + 17x17 = 684 hashes instead of 65,536).
	const (
		e1w = WorldW/16 + 1 // 9
		e2w = WorldW/8 + 1  // 17
		rw  = WorldW/32 + 1 // 5
	)
	latE1 := buildLattice(0, 0, e1w, e1w, worldSeed)
	latE2 := buildLattice(0, 0, e2w, e2w, worldSeed+1)
	latR := buildLattice(0, 0, rw, rw, worldSeed+2)
	latM := buildLattice(0, 0, e2w, e2w, worldSeed+3)

	// Background fill is water (most edges), skipping water paths completely.
	sb.WriteString(`<rect width="64" height="64" fill="` + mmColors[TWater] + `"/>`)

	var paths [numTerrain]strings.Builder
	var lmPath strings.Builder
	var row [cells]int
	for r := 0; r < cells; r++ {
		wy := r * mmStep
		e1y, fy1 := wy>>4, wy&15
		iy1 := 16 - fy1
		e2y, fy2 := wy>>3, wy&7
		iy2 := 8 - fy2
		ry, fyr := wy>>5, wy&31
		iyr := 32 - fyr
		e1Row := e1y * e1w
		e2Row := e2y * e2w
		rRow := ry * rw
		edgeY := wy
		if WorldH-1-wy < edgeY {
			edgeY = WorldH - 1 - wy
		}
		for c := 0; c < cells; c++ {
			wx := c * mmStep
			e1x, fx1 := wx>>4, wx&15
			ix1 := 16 - fx1
			i1 := e1Row + e1x
			e1 := ((latE1[i1]*ix1+latE1[i1+1]*fx1)*iy1 + (latE1[i1+e1w]*ix1+latE1[i1+e1w+1]*fx1)*fy1) >> 8

			e2x, fx2 := wx>>3, wx&7
			ix2 := 8 - fx2
			i2 := e2Row + e2x
			e2 := ((latE2[i2]*ix2+latE2[i2+1]*fx2)*iy2 + (latE2[i2+e2w]*ix2+latE2[i2+e2w+1]*fx2)*fy2) >> 6

			elev := (2*e1 + e2) / 3
			edge := wx
			if WorldW-1-wx < edge {
				edge = WorldW - 1 - wx
			}
			if edgeY < edge {
				edge = edgeY
			}
			if edge < 6 {
				elev -= (6 - edge) * 60
			}
			dx := wx - WorldW/2
			if dx < 0 {
				dx = -dx
			}
			dy := wy - WorldH/2
			if dy < 0 {
				dy = -dy
			}
			cd := dx
			if dy > cd {
				cd = dy
			}
			if cd < 10 {
				w := 10 - cd
				elev = (elev*(10-w) + 490*w) / 10
			}
			if elev < 330 {
				row[c] = TWater
				continue
			}
			if elev > 700 {
				row[c] = TMountain
				continue
			}
			rx, fxr := wx>>5, wx&31
			ixr := 32 - fxr
			ir := rRow + rx
			rv := ((latR[ir]*ixr+latR[ir+1]*fxr)*iyr + (latR[ir+rw]*ixr+latR[ir+rw+1]*fxr)*fyr) >> 10
			if rv > 496 && rv < 528 {
				row[c] = TWater
				continue
			}
			if elev < 370 {
				row[c] = TSand
				continue
			}
			m := ((latM[i2]*ix2+latM[i2+1]*fx2)*iy2 + (latM[i2+e2w]*ix2+latM[i2+e2w+1]*fx2)*fy2) >> 6
			if dx < 6 && dy < 6 {
				m -= 220
			}
			if m > 585 {
				row[c] = TForest
			} else if hash32(wx, wy, worldSeed+4)%23 == 0 {
				row[c] = TFlowers
			} else {
				row[c] = TGrass
			}
		}
		rStr := itoa(r)
		for c := 0; c < cells; c++ {
			if landmarkOnTile(c*mmStep, wy, row[c]) != LNone {
				lmPath.WriteByte('M')
				lmPath.WriteString(itoa(c))
				lmPath.WriteByte(' ')
				lmPath.WriteString(rStr)
				lmPath.WriteString("h1v1h-1z")
			}
		}
		for c := 0; c < cells; {
			t := row[c]
			end := c + 1
			for end < cells && row[end] == t {
				end++
			}
			if t != TWater {
				w := itoa(end - c)
				p := &paths[t]
				p.WriteByte('M')
				p.WriteString(itoa(c))
				p.WriteByte(' ')
				p.WriteString(rStr)
				p.WriteByte('h')
				p.WriteString(w)
				p.WriteString("v1h-")
				p.WriteString(w)
				p.WriteByte('z')
			}
			c = end
		}
	}
	for t := 0; t < numTerrain; t++ {
		if t != TWater && paths[t].Len() > 0 {
			sb.WriteString(`<path fill="` + mmColors[t] + `" d="` + paths[t].String() + `"/>`)
		}
	}
	if lmPath.Len() > 0 {
		sb.WriteString(`<path fill="#ffe066" opacity=".85" d="` + lmPath.String() + `"/>`)
	}

	// Deduplicate marker cells into one <path> per layer using flat arrays (zero map hashing).
	writeDots := func(fill string, list []int) {
		if len(list) == 0 {
			return
		}
		sb.WriteString(`<path fill="` + fill + `" d="`)
		for _, k := range list {
			sb.WriteByte('M')
			sb.WriteString(itoa(k & 63))
			sb.WriteByte(' ')
			sb.WriteString(itoa(k >> 6))
			sb.WriteString("h1v1h-1z")
		}
		sb.WriteString(`"/>`)
	}
	if len(buildings) > 0 {
		var seen [cells * cells]bool
		var list []int
		for _, b := range buildings {
			k := (b.Y>>1)*cells + (b.X >> 1)
			if !seen[k] {
				seen[k] = true
				list = append(list, k)
			}
		}
		writeDots("#c0392b", list)
	}
	if len(sites) > 0 {
		var seen [cells * cells]bool
		var list []int
		for _, s := range sites {
			k := (s.Y>>1)*cells + (s.X >> 1)
			if !seen[k] {
				seen[k] = true
				list = append(list, k)
			}
		}
		writeDots("#f2c14e", list)
	}
	if len(joinOrder) > 0 {
		var seen [cells * cells]bool
		var list []int
		for _, a := range joinOrder {
			v := villagers[a]
			k := (v.Y>>1)*cells + (v.X >> 1)
			if !seen[k] {
				seen[k] = true
				list = append(list, k)
			}
		}
		writeDots("#ffffff", list)
	}

	// Pulsing magenta dot for the seasonal Wandering Merchant camp.
	m := merchantOffer(time.Now())
	sb.WriteString(`<rect x="` + itoa(m.X/mmStep) + `" y="` + itoa(m.Y/mmStep) + `" width="1.5" height="1.5" fill="#ff4dd2"><animate attributeName="opacity" values="1;.2;1" dur="1.4s" repeatCount="indefinite"/></rect>`)

	ox, oy := viewOrigin(cx, cy)
	sb.WriteString(`<rect x="` + itoa(ox/mmStep) + `" y="` + itoa(oy/mmStep) + `" width="` + itoa(ViewW/mmStep) + `" height="` + itoa(ViewH/mmStep) + `" fill="none" stroke="#ffeb3b" stroke-width=".4"/>`)
	sb.WriteString(`</svg>`)
	return sb.String()
}
