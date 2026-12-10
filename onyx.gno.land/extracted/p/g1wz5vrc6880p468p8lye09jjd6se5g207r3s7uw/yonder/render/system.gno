package render

import (
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

const (
	center    = 320
	orbitMin  = 44  // pixel radius of the innermost orbit
	orbitSpan = 256 // pixels from innermost to outermost orbit
)

// orbitPx maps an orbit to a pixel radius on a square-root scale, so tight
// inner orbits and distant outer ones fit on one picture.
func orbitPx(a, aMax int64) int64 {
	if aMax <= 0 {
		return orbitMin
	}
	if a > aMax {
		a = aMax
	}
	return orbitMin + orbitSpan*cosmos.Isqrt(uint64(a)*1_000_000/uint64(aMax))/1000
}

// SystemSVG draws a star system as it is at block `height`. Each planet is
// placed where the chain says it is, then keeps gliding (an SVG animation, no
// script). At speed 1 it glides at the chain's own pace: one orbit lasts its
// period in blocks times the block time, and reloading re-syncs it with the
// chain. A higher speed is a time-lapse; no orbit then takes under 2 seconds,
// so the innermost worlds stay visible instead of flickering.
func SystemSVG(s cosmos.System, height, speed int64) string {
	if speed < 1 {
		speed = 1
	}
	st := s.Star
	aMax := s.HZOuterMAU
	if k := len(s.Planets); k > 0 && s.Planets[k-1].OrbitMAU > aMax {
		aMax = s.Planets[k-1].OrbitMAU
	}

	out := svgOpen + phone(640) + glows + background(s.X, s.Y, 70)

	// Habitable zone band.
	if s.HZInnerMAU < aMax {
		ri, ro := orbitPx(s.HZInnerMAU, aMax), orbitPx(s.HZOuterMAU, aMax)
		out += `%3Ccircle cx='320' cy='320' r='` + n((ri+ro)/2) + `' fill='none' stroke='%233ddc84' stroke-opacity='.13' stroke-width='` + n(ro-ri+1) + `'/%3E`
	}

	// The star: glow plus disc, sized from its real radius.
	sr := 10 + cosmos.Isqrt(uint64(st.RadiusMS))/4
	if sr > 30 {
		sr = 30
	}
	out += `%3Ccircle cx='320' cy='320' r='` + n(sr*3) + `' fill='url(%23g` + n(int64(st.Class)) + `)' opacity='.6'/%3E`
	out += `%3Ccircle cx='320' cy='320' r='` + n(sr) + `' fill='` + hex(st.Color()) + `'/%3E`

	for _, p := range s.Planets {
		r := orbitPx(p.OrbitMAU, aMax)
		out += `%3Ccircle cx='320' cy='320' r='` + n(r) + `' fill='none' stroke='%238aa0c8' stroke-opacity='.25'/%3E`
		// Letter on the ring itself, so it stays readable while planets move.
		out += cls("s", text(center+4, center-r-3, "11", "%237d8aa6", "monospace", p.Letter))

		deg := p.AngleAt(height) / 1000
		xs := n(center + r*cosmos.Cos(deg)/10000)
		ys := n(center - r*cosmos.Sin(deg)/10000)
		pr := 2 + cosmos.Isqrt(uint64(p.RadiusCE))/3

		periodBlocks := p.PeriodMDays / cosmos.MilliDaysPerBlock
		if periodBlocks < 1 {
			periodBlocks = 1
		}
		out += `%3Cg%3E`
		if p.Rings {
			out += `%3Cellipse cx='` + xs + `' cy='` + ys + `' rx='` + n(pr*2+2) + `' ry='` + n(pr/2+1) + `' fill='none' stroke='%23e9dcc0' stroke-opacity='.8'/%3E`
		}
		out += `%3Ccircle cx='` + xs + `' cy='` + ys + `' r='` + n(pr) + `' fill='` + hex(p.Type.Color()) + `'/%3E`
		if p.Habitable() {
			out += `%3Ccircle cx='` + xs + `' cy='` + ys + `' r='` + n(pr+4) + `' fill='none' stroke='%233ddc84'/%3E`
		}
		// Counter-clockwise, like the maths that placed it.
		out += `%3CanimateTransform attributeName='transform' type='rotate' from='0 320 320' to='-360 320 320' dur='` + seconds(orbitTenths(periodBlocks, speed)) + `s' repeatCount='indefinite'/%3E%3C/g%3E`
	}

	out += cls("t", text(16, 30, "18", "%23e8ecf5", "Georgia,serif", s.Name))
	out += cls("s", text(16, 54, "12", "%238a93a8", "monospace", st.Spectral()+" · ("+n(s.X)+", "+n(s.Y)+")"))
	out += cls("s", text(16, 624, "12", "%238a93a8", "monospace", "block "+n(height)))
	return out + `%3C/svg%3E`
}

// orbitTenths is how long one drawn orbit lasts, in tenths of a second.
func orbitTenths(periodBlocks, speed int64) int64 {
	t := periodBlocks * BlockTenths / speed
	if speed > 1 && t < 20 {
		t = 20
	}
	if t < 1 {
		t = 1
	}
	return t
}
