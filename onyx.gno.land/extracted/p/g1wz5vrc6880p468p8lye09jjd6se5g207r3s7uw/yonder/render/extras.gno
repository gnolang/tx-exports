package render

import (
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

// Asteroid belts and comets are decided from the system's coordinates like
// everything else, so every view of a system agrees on them.

// AsteroidBelt reports whether system s has an asteroid belt, and its orbit
// in mAU. About 4 systems in 10 with two or more planets have one, in the
// widest gap between neighbouring orbits (where, as with Mars and Jupiter,
// no planet could form), if that gap is wide enough.
func AsteroidBelt(s cosmos.System) (int64, bool) {
	if len(s.Planets) < 2 || cosmos.Noise(s.X, s.Y, 710)%10 >= 4 {
		return 0, false
	}
	best, at := int64(0), 0
	for i := 0; i+1 < len(s.Planets); i++ {
		if ratio := s.Planets[i+1].OrbitMAU * 100 / s.Planets[i].OrbitMAU; ratio > best {
			best, at = ratio, i
		}
	}
	if best < 180 {
		return 0, false
	}
	return cosmos.Isqrt(uint64(s.Planets[at].OrbitMAU * s.Planets[at+1].OrbitMAU)), true
}

// HasComet reports whether a comet visits system s (about 3 in 10).
func HasComet(s cosmos.System) bool {
	return cosmos.Noise(s.X, s.Y, 720)%10 < 3
}

// belt draws an asteroid belt of half-width r: scattered rocks in two layers,
// the brighter one glinting.
func belt(s cosmos.System, r int64) string {
	dim, bright := "", ""
	for k := uint64(0); k < 180; k++ {
		v := cosmos.Noise(s.X, s.Y, 800+k)
		deg := int64(k*2) + int64(v%2)
		rr := r * (93 + int64((v>>8)%15)) / 100
		x := sceneCX + rr*cosmos.Cos(deg)/10000
		y := sceneCY - rr*sceneTilt/100*cosmos.Sin(deg)/10000 + int64((v>>16)%5) - 2
		seg := "M" + n(x) + " " + n(y) + "h0"
		if k%4 == 0 {
			bright += seg
		} else {
			dim += seg
		}
	}
	out := `%3Cpath stroke='%23c9bda6' stroke-opacity='.8' stroke-linecap='round' stroke-width='2' d='` + dim + `'/%3E`
	out += `%3Cpath stroke='%23fff6e0' stroke-linecap='round' stroke-width='2.6' d='` + bright + `'%3E%3Canimate attributeName='opacity' values='.2;.9;.2' dur='3s' repeatCount='indefinite'/%3E%3C/path%3E`
	return out + cls("m", text(sceneCX-r*7/10-30, sceneCY+r*sceneTilt/100*7/10+15, "11", "%23b8b0a0", "sans-serif", "asteroid belt"))
}

// comet draws a comet on a long ellipse with the star at one focus. Its
// points are spaced in equal steps of time (Kepler's equation, solved by
// iteration), so it crawls far out and whips around the star.
func comet(s cosmos.System) string {
	v := cosmos.Noise(s.X, s.Y, 721)
	a := int64(170 + (v>>8)%70)   // semi-major axis, px
	b := a * 527 / 1000           // semi-minor axis for eccentricity 0.85
	phi := int64((v >> 16) % 360) // orientation in the orbital plane
	dur := n(int64(30 + (v>>28)%25))
	cp, sp := cosmos.Cos(phi), cosmos.Sin(phi)

	xs := make([]int64, cometSteps+1)
	ys := make([]int64, cometSteps+1)
	for k := int64(0); k <= cometSteps; k++ {
		m := k * 360 / cometSteps // mean anomaly, degrees
		e := m
		for i := 0; i < 12; i++ { // E = M + e sin E, e = 0.85 (48.7 degrees)
			e = m + 487*cosmos.Sin(e)/100000
		}
		x := a * (cosmos.Cos(e) - 8500) / 10000 // the star is at the origin
		y := b * cosmos.Sin(e) / 10000
		xr := (x*cp - y*sp) / 10000
		yr := (x*sp + y*cp) / 10000
		xs[k] = sceneCX + xr
		ys[k] = sceneCY - yr*sceneTilt/100
	}
	motion := motionAttrs(newTrack(xs, ys), dur, keyTimesComet)
	out := `%3Cg%3E%3Crect x='-72' y='-4' width='70' height='8' rx='4' fill='url(%23ct)' opacity='.35'/%3E%3Crect x='-90' y='-1.5' width='88' height='3' fill='url(%23ct)'/%3E` + motion + ` rotate='auto'/%3E%3C/g%3E`
	return out + `%3Cg%3E%3Ccircle r='9' fill='url(%23cm)'/%3E%3Ccircle r='2.4' fill='%23fff'/%3E` + motion + `/%3E%3C/g%3E`
}
