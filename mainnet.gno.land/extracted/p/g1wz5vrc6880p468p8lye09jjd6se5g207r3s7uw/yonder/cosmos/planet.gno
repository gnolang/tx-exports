package cosmos

// PlanetType describes what a planet is like.
type PlanetType uint8

const (
	Molten     PlanetType = iota // lava world, too close to its star
	Barren                       // airless rock
	Greenhouse                   // thick, scorching atmosphere
	Desert                       // dry world
	Terran                       // continents and oceans: the rare prize
	Ocean                        // global ocean
	Frozen                       // ice-covered rock
	GasGiant                     // hydrogen giant
	IceGiant                     // water and ammonia giant
	Dwarf                        // small icy body
	numPlanetTypes
)

var planetTypeNames = [numPlanetTypes]string{
	"molten world", "barren world", "greenhouse world", "desert world",
	"terran world", "ocean world", "frozen world", "gas giant", "ice giant", "dwarf planet",
}

var planetColors = [numPlanetTypes]string{
	"#ff6a3d", "#9a9a9a", "#e8c27a", "#d9a066", "#4fa36b", "#3b7dd8", "#cfe8f3", "#d8b48a", "#7fc8d8", "#b9b2a8",
}

// radius range per type, in hundredths of Earth radii
var planetSizes = [numPlanetTypes][2]int64{
	{30, 150}, {20, 160}, {80, 150}, {50, 180}, {80, 160},
	{90, 220}, {30, 150}, {600, 1400}, {300, 600}, {10, 40},
}

func (t PlanetType) String() string { return planetTypeNames[t] }

// Color returns an RGB colour for drawing the planet.
func (t PlanetType) Color() string { return planetColors[t] }

// Planet is one world orbiting a star.
type Planet struct {
	Index       int    // 0 = innermost
	Letter      string // "b", "c", ... as in exoplanet catalogues
	Type        PlanetType
	OrbitMAU    int64 // orbit radius (semi-major axis), mAU
	PeriodMDays int64 // orbital period, milli-days (Kepler's third law)
	PhaseMDeg   int64 // angle at block 0, milli-degrees
	RadiusCE    int64 // radius, hundredths of Earth radii
	Rings       bool
	Moons       int64
	InHabitable bool // orbit lies inside the habitable zone
}

const letters = "bcdefghi"

// Habitable reports whether the planet could host life as we know it.
func (p Planet) Habitable() bool {
	return p.InHabitable && (p.Type == Terran || p.Type == Ocean)
}

// AngleAt returns where the planet is on its orbit at a block height, in
// milli-degrees. One in-game day passes per block, so inner planets of small
// stars visibly race around while outer giants barely move.
func (p Planet) AngleAt(height int64) int64 {
	periodBlocks := p.PeriodMDays / MilliDaysPerBlock
	if periodBlocks < 1 {
		periodBlocks = 1
	}
	if height < 0 {
		height = 0
	}
	progress := (height % periodBlocks) * 360_000 / periodBlocks
	return (p.PhaseMDeg + progress) % 360_000
}

// period applies Kepler's third law: T = 365.25 days * a^1.5 / sqrt(M),
// with a in mAU and M in milli-suns; the result is in milli-days.
//
// sqrt(a/M) is computed as isqrt(a * 1e12 / M) = 1e6 * sqrt(a/M), which keeps
// every intermediate below 2^64 for a <= MaxOrbitMAU and M >= 80.
func period(aMAU, massMS int64) int64 {
	s := uint64(isqrt(uint64(aMAU) * 1_000_000_000_000 / uint64(massMS)))
	return int64(uint64(aMAU) * s * 36525 / 100_000_000)
}

func makePlanets(x, y int64, sys *System) []Planet {
	r := newRng(cellHash(x, y, saltPlanet))
	star := sys.Star

	// Hot, massive stars blow their discs away; sun-like stars keep the most.
	var lo, hi int64
	switch star.Class {
	case ClassO, ClassB:
		lo, hi = 0, 3
	case ClassA:
		lo, hi = 0, 5
	case ClassM:
		lo, hi = 0, 6
	default:
		lo, hi = 1, MaxPlanets
	}
	n := r.between(lo, hi)

	// First orbit: beyond the dust sublimation edge, ~0.1 AU * sqrt(L).
	sqrtL := isqrt(uint64(star.LumMS) * 1000) // 1000 * sqrt(L)
	a := sqrtL / 10 * r.between(100, 300) / 100
	if a < 15 {
		a = 15
	}

	var out []Planet
	for i := int64(0); i < n; i++ {
		if a > MaxOrbitMAU {
			break
		}
		p := Planet{
			Index:    int(i),
			Letter:   letters[i : i+1],
			OrbitMAU: a,
		}
		p.Type = planetType(r, a, sys)
		p.InHabitable = a >= sys.HZInnerMAU && a <= sys.HZOuterMAU
		size := planetSizes[p.Type]
		p.RadiusCE = r.between(size[0], size[1])
		p.PeriodMDays = period(a, star.MassMS)
		p.PhaseMDeg = r.between(0, 359_999)
		switch p.Type {
		case GasGiant, IceGiant:
			p.Rings = r.percent(40)
			p.Moons = r.between(2, 24)
		case Terran, Ocean, Desert, Frozen:
			p.Rings = r.percent(3)
			p.Moons = r.between(0, 3)
		default:
			p.Rings = false
			p.Moons = r.between(0, 1)
		}
		out = append(out, p)

		// Next orbit 1.5x to 2.3x further out (a Titius-Bode-like spacing).
		a = a * r.between(1500, 2300) / 1000
	}
	return out
}

// planetType decides what forms at distance a, using the star's zones.
func planetType(r *rng, a int64, sys *System) PlanetType {
	roll := r.intn(100)
	switch {
	case a < sys.HZInnerMAU*6/10:
		if roll < 55 {
			return Molten
		}
		return Barren
	case a < sys.HZInnerMAU:
		switch {
		case roll < 40:
			return Greenhouse
		case roll < 70:
			return Desert
		default:
			return Barren
		}
	case a <= sys.HZOuterMAU:
		switch {
		case roll < 20:
			return Terran
		case roll < 38:
			return Ocean
		case roll < 70:
			return Desert
		default:
			return Barren
		}
	case a < sys.FrostMAU:
		switch {
		case roll < 45:
			return Frozen
		case roll < 75:
			return Barren
		default:
			return Desert
		}
	default:
		switch {
		case roll < 45:
			return GasGiant
		case roll < 75:
			return IceGiant
		default:
			return Dwarf
		}
	}
}
