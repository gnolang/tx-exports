package cosmos

import "strconv"

// Class is a star's spectral class, from hottest (O) to coolest (M).
type Class uint8

const (
	ClassO Class = iota
	ClassB
	ClassA
	ClassF
	ClassG
	ClassK
	ClassM
	numClasses
)

// classInfo holds the real-astronomy ranges of one spectral class.
// "hot" values are for subclass 0, "cool" values for subclass 9.
type classInfo struct {
	letter            string
	weight            uint64 // how common, per million stars
	tempHot, tempCool int64  // surface temperature, K
	massHot, massCool int64  // mass, milli-suns
	color             string // rendering colour
	name              string
}

// Frequencies follow observed main-sequence stars (red dwarfs are about 3 in 4
// stars); O stars are boosted from ~1 in 3 million to 1 in 100,000 so that
// explorers can actually find one.
var classes = [numClasses]classInfo{
	{"O", 10, 41000, 31000, 60000, 16000, "#9bb0ff", "blue giant"},
	{"B", 1_300, 30000, 10500, 16000, 2100, "#aabfff", "blue-white star"},
	{"A", 6_000, 10000, 7600, 2100, 1400, "#cad7ff", "white star"},
	{"F", 30_000, 7500, 6100, 1400, 1040, "#f8f7ff", "yellow-white star"},
	{"G", 76_000, 6000, 5300, 1040, 800, "#fff4ea", "yellow dwarf"},
	{"K", 121_000, 5200, 3900, 800, 450, "#ffd2a1", "orange dwarf"},
	{"M", 765_690, 3800, 2400, 450, 80, "#ffb07a", "red dwarf"},
}

// Star is the sun of a system.
type Star struct {
	Class    Class
	Subclass int64 // 0 (hottest) .. 9 (coolest), as in "G2"
	TempK    int64 // surface temperature
	MassMS   int64 // mass in milli-suns
	LumMS    int64 // luminosity in milli-suns
	RadiusMS int64 // radius in milli-sun-radii
}

// Spectral returns the spectral type, e.g. "G2".
func (s Star) Spectral() string {
	return classes[s.Class].letter + strconv.FormatInt(s.Subclass, 10)
}

// Color returns an RGB colour for drawing the star.
func (s Star) Color() string { return classes[s.Class].color }

// Kind returns a plain-language description, e.g. "yellow dwarf".
func (s Star) Kind() string { return classes[s.Class].name }

func makeStar(x, y int64) Star {
	r := newRng(cellHash(x, y, saltStar))
	cls := pickClass(r)
	ci := classes[cls]
	sub := r.between(0, 9)

	s := Star{Class: cls, Subclass: sub}
	s.TempK = lerp(ci.tempHot, ci.tempCool, sub)
	s.MassMS = lerp(ci.massHot, ci.massCool, sub)
	s.LumMS = luminosity(s.MassMS)
	s.RadiusMS = radius(s.LumMS, s.TempK)
	return s
}

// pickClass draws a spectral class by weight. It must be the first draw from
// the star's stream, so ClassAt and makeStar always agree.
func pickClass(r *rng) Class {
	roll := r.intn(1_000_000)
	acc := uint64(0)
	for i := Class(0); i < numClasses; i++ {
		acc += classes[i].weight
		if roll < acc {
			return i
		}
	}
	return ClassM
}

// ClassAt returns only the spectral class of the star at (x, y), and false if
// there is none. It is far cheaper than SystemAt, for maps that show many
// stars at once.
func ClassAt(x, y int64) (Class, bool) {
	if !Exists(x, y) {
		return 0, false
	}
	return pickClass(newRng(hashCell(hashColumn(rootStar, x), y))), true
}

// lerp interpolates from a (sub 0) to b (sub 9).
func lerp(a, b, sub int64) int64 { return a + (b-a)*sub/9 }

// luminosity applies the main-sequence mass-luminosity relation (milli-suns):
//
//	M < 0.43:      L = 0.23 M^2.25   (2.25 ~ the observed 2.3)
//	0.43 .. 2:     L = M^4
//	2 .. 55:       L = 1.4 M^3.5
//	> 55:          L = 32000 M
func luminosity(m int64) int64 {
	um := uint64(m)
	var l uint64
	switch {
	case m < 430:
		q := uint64(isqrt(uint64(isqrt(um * 1_000_000_000)))) // 1000 * (m/1000)^0.25
		l = 230 * um * um * q / 1_000_000_000
	case m < 2000:
		l = um * um * um * um / 1_000_000_000
	case m < 55000:
		s := uint64(isqrt(um * 1000)) // 1000 * sqrt(M), with M in suns
		l = (um * um * um / 1_000_000) * 1400 * s / 1_000_000
	default:
		l = 32_000 * um
	}
	if l < 1 {
		l = 1
	}
	return int64(l)
}

// radius applies Stefan-Boltzmann: R = sqrt(L) * (5778 / T)^2, in milli-sun-radii.
func radius(lumMS, tempK int64) int64 {
	return isqrt(uint64(lumMS)*1000) * 5778 * 5778 / (tempK * tempK)
}
