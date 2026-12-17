package render

import (
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

// SVG moves an object along a path at constant speed unless told otherwise.
// A circular orbit seen at a slant is not like that: the planet sweeps equal
// angles in equal times, so on screen it crosses the front and back of the
// ellipse quickly and lingers at the sides. A track samples the path at equal
// time steps and gives SVG the matching keyPoints, so the motion is right and
// other animations (the depth scaling) can follow the same clock.

const orbitSteps = 24 // one point every 15 degrees
const cometSteps = 48

// Uniform keyTimes for the two step counts, built once in init.
var keyTimesOrbit, keyTimesComet string

func buildKeyTimes(steps int64) string {
	s := ""
	for k := int64(0); k <= steps; k++ {
		if k > 0 {
			s += ";"
		}
		s += frac3(k * 1000 / steps)
	}
	return s
}

// frac3 formats thousandths in 0..1000 as "0.042" or "1".
func frac3(v int64) string {
	if v >= 1000 {
		return "1"
	}
	d := n(v)
	for len(d) < 3 {
		d = "0" + d
	}
	return "0." + d
}

// dec2 formats hundredths: 118 -> "1.18", 82 -> "0.82".
func dec2(v int64) string {
	frac := v % 100
	s := n(v/100) + "."
	if frac < 10 {
		s += "0"
	}
	return s + n(frac)
}

// track is a closed path through points visited at equal time steps.
type track struct {
	path      string // M x y L x y ...
	keyPoints string // how far along the path each point is, 0..1
}

func newTrack(xs, ys []int64) track {
	path := "M" + n(xs[0]) + " " + n(ys[0])
	cum := make([]int64, len(xs))
	for k := 1; k < len(xs); k++ {
		path += "L" + n(xs[k]) + " " + n(ys[k])
		dx, dy := xs[k]-xs[k-1], ys[k]-ys[k-1]
		cum[k] = cum[k-1] + cosmos.Isqrt(uint64(dx*dx+dy*dy)*100) // tenths of a pixel
	}
	total := cum[len(cum)-1]
	if total == 0 {
		total = 1
	}
	kp := ""
	for k := range cum {
		if k > 0 {
			kp += ";"
		}
		kp += frac3(cum[k] * 1000 / total)
	}
	return track{path, kp}
}

// orbitTrack samples a circular orbit of radius r (pixels, before tilting)
// starting at angle deg0, and returns the track and the depth scale at each
// point: larger in front of the star (towards the viewer), smaller behind.
func orbitTrack(r, deg0 int64) (track, string) {
	xs := make([]int64, orbitSteps+1)
	ys := make([]int64, orbitSteps+1)
	scale := ""
	ry := r * sceneTilt / 100
	for k := int64(0); k <= orbitSteps; k++ {
		deg := deg0 + k*360/orbitSteps
		sin := cosmos.Sin(deg)
		xs[k] = sceneCX + r*cosmos.Cos(deg)/10000
		ys[k] = sceneCY - ry*sin/10000
		if k > 0 {
			scale += ";"
		}
		scale += dec2(100 - 18*sin/10000)
	}
	return newTrack(xs, ys), scale
}

// motionAttrs is the shared part of an animateMotion along a track.
func motionAttrs(t track, dur, keyTimes string) string {
	return `%3CanimateMotion dur='` + dur + `s' repeatCount='indefinite' calcMode='linear' keyTimes='` + keyTimes + `' keyPoints='` + t.keyPoints + `' path='` + t.path + `'`
}
