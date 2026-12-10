// Package cosmos generates the Yonder universe.
//
// Every star system is a pure function of its coordinates: nothing is stored,
// nothing is random, and every node computes exactly the same result. All maths
// is integer (fixed-point), so the output never depends on floating-point quirks.
//
// Units used throughout:
//   - distances in milli-AU (mAU): 1000 mAU = the Earth-Sun distance
//   - masses and luminosities in milli-suns: 1000 = our Sun
//   - temperatures in kelvin
//   - orbital periods in milli-days; one in-game day passes per block
//   - angles in milli-degrees (0..359999)
//
// The package imports nothing chain-specific, so it is plain Go as well as Gno:
// any realm can import it, and it can be compiled for the browser.
package cosmos

const (
	// MaxCoord bounds the galaxy: valid coordinates are -MaxCoord..MaxCoord on
	// both axes, about 4 trillion cells.
	MaxCoord int64 = 1_000_000

	// SectorSize is the width and height of a sector, in cells.
	SectorSize int64 = 16

	// SystemPerMille is how many cells in 1000 hold a star system.
	SystemPerMille uint64 = 160

	// MaxPlanets is the most planets a system can have.
	MaxPlanets = 8

	// MaxOrbitMAU caps orbit sizes at 1000 AU.
	MaxOrbitMAU int64 = 1_000_000

	// MilliDaysPerBlock is how much in-game time passes per block: one day.
	MilliDaysPerBlock int64 = 1000
)

// Salts separate the independent random streams drawn for one cell.
const (
	saltExists uint64 = 1
	saltStar   uint64 = 2
	saltPlanet uint64 = 3
	saltName   uint64 = 4
)

// System is everything that exists at one coordinate.
type System struct {
	X, Y    int64
	Name    string
	Star    Star
	Planets []Planet

	// Zones around the star, in mAU.
	HZInnerMAU int64 // habitable zone starts (too hot inside)
	HZOuterMAU int64 // habitable zone ends (too cold outside)
	FrostMAU   int64 // frost line: beyond it, ices survive and giants form
}

// Coord is a cell position.
type Coord struct{ X, Y int64 }

// Valid reports whether (x, y) lies inside the galaxy.
func Valid(x, y int64) bool {
	return x >= -MaxCoord && x <= MaxCoord && y >= -MaxCoord && y <= MaxCoord
}

// Exists reports whether a star system sits at (x, y).
func Exists(x, y int64) bool {
	if !Valid(x, y) {
		return false
	}
	return hashCell(hashColumn(rootExists, x), y)%1000 < SystemPerMille
}

// SystemAt returns the star system at (x, y), and false if the cell is empty
// or outside the galaxy.
func SystemAt(x, y int64) (System, bool) {
	if !Exists(x, y) {
		return System{}, false
	}
	star := makeStar(x, y)
	sys := System{
		X:    x,
		Y:    y,
		Name: starName(x, y),
		Star: star,
	}
	sys.HZInnerMAU = isqrt(uint64(star.LumMS) * 1_000_000 / 1100) // sqrt(L/1.1) AU
	sys.HZOuterMAU = isqrt(uint64(star.LumMS) * 1_000_000 / 530)  // sqrt(L/0.53) AU
	sys.FrostMAU = isqrt(uint64(star.LumMS)*1000) * 27 / 10       // 2.7 * sqrt(L) AU
	sys.Planets = makePlanets(x, y, &sys)
	return sys, true
}

// SectorOf returns the sector that contains cell (x, y).
func SectorOf(x, y int64) (sx, sy int64) {
	return floorDiv(x, SectorSize), floorDiv(y, SectorSize)
}

// SectorSystems lists the systems in sector (sx, sy), row by row.
func SectorSystems(sx, sy int64) []Coord {
	var out []Coord
	for _, p := range SectorStars(sx, sy) {
		out = append(out, Coord{p.X, p.Y})
	}
	return out
}

// StarPoint is a star's position and class: enough to draw it on a map.
type StarPoint struct {
	X, Y  int64
	Class Class
}

// SectorStars lists the stars of sector (sx, sy) with their classes, column
// by column. It is the cheap way to map many sectors: it never builds planets.
func SectorStars(sx, sy int64) []StarPoint {
	return AreaStars(sx*SectorSize, sy*SectorSize, SectorSize, SectorSize)
}

// AreaStars lists the stars in a w x h block of cells whose south-west corner
// is (x0, y0), row by row from the south. Cells outside the galaxy are
// skipped. Each column's first hash rounds are computed once, so a scan costs
// about one hash per cell; the gas grows with w*h, so keep blocks small.
func AreaStars(x0, y0, w, h int64) []StarPoint {
	var out []StarPoint
	cols := make([]uint64, w)
	starCols := make([]uint64, w)
	for i := int64(0); i < w; i++ {
		cols[i] = hashColumn(rootExists, x0+i)
	}
	for y := y0; y < y0+h; y++ {
		if y < -MaxCoord || y > MaxCoord {
			continue
		}
		for i := int64(0); i < w; i++ {
			x := x0 + i
			if x < -MaxCoord || x > MaxCoord || hashCell(cols[i], y)%1000 >= SystemPerMille {
				continue
			}
			if starCols[i] == 0 {
				starCols[i] = hashColumn(rootStar, x)
			}
			out = append(out, StarPoint{x, y, pickClass(newRng(hashCell(starCols[i], y)))})
		}
	}
	return out
}

// Distance returns the distance between two cells, in cells (rounded down).
func Distance(x1, y1, x2, y2 int64) int64 {
	dx, dy := x2-x1, y2-y1
	return isqrt(uint64(dx*dx + dy*dy))
}

// floorDiv divides rounding towards minus infinity, so cell -1 is in sector -1.
func floorDiv(a, b int64) int64 {
	q := a / b
	if (a%b != 0) && ((a < 0) != (b < 0)) {
		q--
	}
	return q
}
