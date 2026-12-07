package kami

import (
	"strconv"

	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
)

type paletteColors struct {
	bg     string
	frame  string
	light  string
	mid    string
	shadow string
	accent string
	ink    string
}

var palettes = [PaletteCount]paletteColors{
	// 0: Washi
	{bg: "#F6F1E7", frame: "#D6CCB8", light: "#FFFDF8", mid: "#E6D9C3", shadow: "#B8A68E", accent: "#C84B31", ink: "#241E19"},
	// 1: Sumi
	{bg: "#15161A", frame: "#2E313A", light: "#3C404C", mid: "#262932", shadow: "#191B22", accent: "#E8C56E", ink: "#EDEAE0"},
	// 2: Vermilion
	{bg: "#211212", frame: "#5C221E", light: "#F06449", mid: "#C83E2B", shadow: "#7A1F18", accent: "#F5D07A", ink: "#FDF3E7"},
	// 3: Indigo
	{bg: "#101826", frame: "#243754", light: "#4F7CAC", mid: "#2D4D76", shadow: "#192B45", accent: "#F2A65A", ink: "#ECF3FB"},
	// 4: Kintsugi
	{bg: "#171412", frame: "#4A3C28", light: "#F4D58D", mid: "#C99E48", shadow: "#735622", accent: "#FFFFFF", ink: "#FAF3E0"},
	// 5: Matcha
	{bg: "#121C16", frame: "#294233", light: "#9AC29D", mid: "#5C8D68", shadow: "#2F5239", accent: "#F2B880", ink: "#ECF5EE"},
}

// sin90Deg stores sin(deg) * 1000 for deg in [0..90] using pure integers.
var sin90Deg = [91]int{
	0, 17, 35, 52, 70, 87, 105, 122, 139, 156,
	174, 191, 208, 225, 242, 259, 276, 292, 309, 326,
	342, 358, 375, 391, 407, 423, 438, 454, 469, 485,
	500, 515, 530, 545, 559, 574, 588, 602, 616, 629,
	643, 656, 669, 682, 695, 707, 719, 731, 743, 755,
	766, 777, 788, 799, 809, 819, 829, 839, 848, 857,
	866, 875, 883, 891, 899, 906, 914, 921, 927, 934,
	940, 946, 951, 956, 961, 966, 970, 974, 978, 982,
	985, 988, 990, 993, 995, 996, 998, 999, 999, 1000,
	1000,
}

func sinMilli(deg int) int {
	d := ((deg % 360) + 360) % 360
	switch {
	case d <= 90:
		return sin90Deg[d]
	case d <= 180:
		return sin90Deg[180-d]
	case d <= 270:
		return -sin90Deg[d-180]
	default:
		return -sin90Deg[360-d]
	}
}

func cosMilli(deg int) int {
	return sinMilli(deg + 90)
}

func polarPoint(cx, cy, radius, deg int) (int, int) {
	x := cx + (radius*cosMilli(deg))/1000
	y := cy + (radius*sinMilli(deg))/1000
	return x, y
}

// RenderCanvas builds an origami SVG canvas using pure integer geometry.
func RenderCanvas(p Patch, gen uint32) *svg.Canvas {
	pal := palettes[int(p.Palette)%PaletteCount]
	const size = 400
	const cx = 200
	const cy = 200

	c := svg.NewCanvas(size, size).WithViewBox(0, 0, size, size)

	// Washi paper background and crisp inner frame.
	bg := svg.NewRectangle(0, 0, size, size, pal.bg)
	frame := svg.NewRectangle(14, 14, size-28, size-28, "none")
	frame.Attr.Stroke = pal.frame
	frame.Attr.StrokeWidth = "2"
	c.Append(bg, frame)

	// Subtle outer halo circle indicating active sequencer density.
	halo := svg.NewCircle(cx, cy, 152, "none")
	halo.Attr.Stroke = pal.frame
	halo.Attr.StrokeWidth = "1"
	halo.Attr.Opacity = "0.7"
	c.Append(halo)

	// Sequencer step ticks around the perimeter (16 steps).
	for step := 0; step < 16; step++ {
		deg := step*22 + step/2 - 90 // ~22.5 deg increments around 360
		tx, ty := polarPoint(cx, cy, 166, deg)
		leadActive := (p.LeadMask & (uint16(1) << uint(step))) != 0
		bassActive := (p.BassMask & (uint16(1) << uint(step))) != 0
		r := 2
		fill := pal.frame
		if leadActive {
			r = 4
			fill = pal.accent
		} else if bassActive {
			r = 3
			fill = pal.light
		}
		dot := svg.NewCircle(tx, ty, r, fill)
		c.Append(dot)
	}

	// Render concentric origami fold layers from outer to inner.
	sym := int(p.Symmetry)
	if sym == 0 {
		sym = 4
	}
	stepDeg := 360 / sym
	layers := int(p.CreaseDepth)
	rng := splitMix64(p.Seed ^ uint64(gen)*0x9e3779b9)

	for layer := 0; layer < layers; layer++ {
		rng = splitMix64(rng)
		outerR := 142 - layer*24
		innerR := outerR - 46 + int(rng%14)
		if innerR < 18 {
			innerR = 18
		}
		layerTwist := layer*int(p.FoldTwist) - 90

		for k := 0; k < sym; k++ {
			baseDeg := layerTwist + k*stepDeg
			halfStep := stepDeg / 2

			tipX, tipY := polarPoint(cx, cy, outerR, baseDeg)
			leftX, leftY := polarPoint(cx, cy, innerR, baseDeg-halfStep)
			rightX, rightY := polarPoint(cx, cy, innerR, baseDeg+halfStep)
			// Inner spine point creates authentic two-tone origami crease shading.
			spineR := innerR / 2
			spineX, spineY := polarPoint(cx, cy, spineR, baseDeg)

			// Left illuminated facet.
			leftColor := pal.light
			if layer%2 == 1 {
				leftColor = pal.mid
			}
			leftPts := ufmt.Sprintf("%d,%d %d,%d %d,%d", tipX, tipY, leftX, leftY, spineX, spineY)
			leftPoly := svg.NewPolygon(leftPts, leftColor)
			leftPoly.Attr.Stroke = pal.ink
			leftPoly.Attr.StrokeWidth = "1"
			leftPoly.Attr.Opacity = "0.94"

			// Right shadowed facet.
			rightColor := pal.mid
			if layer%2 == 1 {
				rightColor = pal.shadow
			}
			rightPts := ufmt.Sprintf("%d,%d %d,%d %d,%d", tipX, tipY, spineX, spineY, rightX, rightY)
			rightPoly := svg.NewPolygon(rightPts, rightColor)
			rightPoly.Attr.Stroke = pal.ink
			rightPoly.Attr.StrokeWidth = "1"
			rightPoly.Attr.Opacity = "0.94"

			c.Append(leftPoly, rightPoly)
		}
	}

	// Central origami jewel / core.
	coreOuter := svg.NewCircle(cx, cy, 16, pal.accent)
	coreOuter.Attr.Stroke = pal.ink
	coreOuter.Attr.StrokeWidth = "1"
	coreInner := svg.NewCircle(cx, cy, 6, pal.light)
	c.Append(coreOuter, coreInner)

	// Minimal generation seal stamp in bottom-right corner.
	seal := svg.NewText(374, 376, "GEN "+strconv.Itoa(int(gen)), pal.ink)
	seal.Attr.Style = "font:600 10px monospace;text-anchor:end;opacity:0.75"
	c.Append(seal)

	return c
}

// RenderSVG returns the raw SVG markup for a Patch.
func RenderSVG(p Patch, gen uint32) string {
	return RenderCanvas(p, gen).String()
}

// RenderMarkdown returns a gnoweb-compatible base64 SVG Markdown image tag.
func RenderMarkdown(p Patch, gen uint32, alt string) string {
	return RenderCanvas(p, gen).Render(alt)
}
