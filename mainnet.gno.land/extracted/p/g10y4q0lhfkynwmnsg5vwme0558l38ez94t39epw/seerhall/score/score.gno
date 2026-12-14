// Package score is Seerhall's scoring math: how a forecast is graded, how
// a rating becomes a level, and what each level is called.
//
// A forecast is a probability in whole percent, from MinProb to MaxProb,
// that a question resolves YES. It is graded with the Brier score
// B = (p - 100·o)², where o is 1 for YES and 0 for NO, and converted to
// points relative to a coin flip:
//
//	Points = 2500 - B
//
// A 50% forecast always earns 0. A confident correct forecast earns up to
// 2499; a confident wrong one loses up to 7301. Points are an affine
// transformation of the Brier score, which is a proper scoring rule: a
// player maximises their expected points by reporting exactly what they
// believe. Exaggerating, hedging or herding all cost points on average.
//
// Ratings are the plain sum of points, so they can go down. Clamping them
// (for example never below zero) would reward reckless forecasts and
// break the property above.
package score

const (
	// MinProb and MaxProb bound a forecast. 0% and 100% are excluded: on a
	// question that is truly uncertain, certainty is never honest.
	MinProb = 1
	MaxProb = 99

	// CoinFlip is the Brier score of a 50% forecast, the zero point.
	CoinFlip = 2500

	// LevelStep sets the level curve: level n starts at LevelStep·(n-1)².
	LevelStep = 2500

	// MaxLevel caps the level curve.
	MaxLevel = 10
)

// ValidProb reports whether p is an acceptable forecast.
func ValidProb(p int) bool {
	return p >= MinProb && p <= MaxProb
}

// Brier returns the Brier score of forecast p (percent) for the outcome,
// scaled to 0..10000. Lower is better. It panics on an invalid forecast.
func Brier(p int, yes bool) int64 {
	if !ValidProb(p) {
		panic("score: forecast out of range")
	}
	d := int64(p)
	if yes {
		d = 100 - d
	}
	return d * d
}

// Points returns the rating change for forecast p (percent) once the
// question resolved: CoinFlip minus the Brier score.
func Points(p int, yes bool) int64 {
	return CoinFlip - Brier(p, yes)
}

// Level returns the level for a rating: 1 + floor(sqrt(rating/LevelStep)),
// at least 1 and at most MaxLevel.
func Level(rating int64) int {
	if rating <= 0 {
		return 1
	}
	n := isqrt(rating / LevelStep)
	if n+1 > MaxLevel {
		return MaxLevel
	}
	return int(n) + 1
}

// LevelFloor returns the rating at which level n starts.
func LevelFloor(n int) int64 {
	if n <= 1 {
		return 0
	}
	k := int64(n - 1)
	return LevelStep * k * k
}

var titles = []string{
	"Apprentice",     // 1
	"Hedge Seer",     // 2
	"Lantern Bearer", // 3
	"Star Reader",    // 4
	"Oracle",         // 5
	"High Oracle",    // 6
	"Archseer",       // 7+
}

// Title returns the name of a level.
func Title(level int) string {
	if level < 1 {
		level = 1
	}
	if level > len(titles) {
		level = len(titles)
	}
	return titles[level-1]
}

// isqrt returns floor(sqrt(n)) for n >= 0.
func isqrt(n int64) int64 {
	if n < 2 {
		return n
	}
	x := n
	y := (x + 1) / 2
	for y < x {
		x = y
		y = (x + n/x) / 2
	}
	return x
}
