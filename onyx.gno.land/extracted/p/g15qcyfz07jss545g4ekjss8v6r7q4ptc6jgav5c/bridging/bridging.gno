// Package bridging is the core of X's Community Notes scorer, written in Gno.
//
// Every rating r (1 = helpful, 0.5 = somewhat, 0 = not helpful) is modelled as
//
//	r ≈ Mu + raterIntercept + noteIntercept + raterFactor × noteFactor
//
// The factor is one number per rater and per note: a position on the one axis that
// best explains how people disagree. A note whose helpfulness is explained by that
// axis (only one side likes it) gets a large |noteFactor| and a small intercept.
// A note that people on both sides rate helpful keeps a high intercept: that is the
// "bridging" signal, and only that intercept can make a note shown.
//
// X trains all parameters at once. On chain we keep one side fixed and solve the
// other exactly: with rater parameters fixed, a note's two parameters are the
// solution of a 2×2 ridge regression whose inputs are five running sums. Adding or
// removing a rating is O(1) and re-solving is O(1), so a rating transaction costs the
// same no matter how many ratings a note already has. The same Solve fits a rater
// from the notes they rated (note parameters fixed), which is how a new rater gets a
// position on the axis. Training offline is the same Solve applied in turns
// (alternating least squares).
//
// The status rule has X's published shape:
// shown ("helpful") when intercept >= HelpfulMin and |factor| < MaxFactor;
// "not helpful" when intercept <= NotHelpfulMax - 0.8 × |factor|;
// otherwise "needs more ratings". A note needs at least MinRatings ratings.
// X's own values are 0.40, 0.50 and -0.05 (XRule). They fit the scale of X's model
// trained on all ratings ever given; a model trained on a smaller slice of ratings
// sits on another scale, so a Model carries its own thresholds, chosen offline.
//
// Source: https://github.com/twitter/communitynotes (Apache-2.0), scoring/src/scoring.
package bridging

import (
	"math"
	"strconv"
)

// X Community Notes core thresholds.
const (
	MinRatings            = 5
	XHelpfulIntercept     = 0.40
	XMaxHelpfulFactor     = 0.50
	XNotHelpfulIntercept  = -0.05
	NotHelpfulFactorSlope = 0.8
)

// Rating values.
const (
	Helpful         = 1.0
	SomewhatHelpful = 0.5
	NotHelpful      = 0.0
)

// Status of a note.
type Status int

const (
	NeedsMoreRatings Status = iota
	CurrentlyHelpful
	CurrentlyNotHelpful
)

// String returns X's own name for the status.
func (s Status) String() string {
	switch s {
	case CurrentlyHelpful:
		return "CURRENTLY_RATED_HELPFUL"
	case CurrentlyNotHelpful:
		return "CURRENTLY_RATED_NOT_HELPFUL"
	}
	return "NEEDS_MORE_RATINGS"
}

// ParseStatus reads X's status names; anything else is NeedsMoreRatings.
func ParseStatus(s string) Status {
	switch s {
	case "CURRENTLY_RATED_HELPFUL":
		return CurrentlyHelpful
	case "CURRENTLY_RATED_NOT_HELPFUL":
		return CurrentlyNotHelpful
	}
	return NeedsMoreRatings
}

// Model holds the global parameters learned offline.
type Model struct {
	Mu           float64 // global intercept
	LambdaI      float64 // ridge penalty on a note's intercept
	LambdaF      float64 // ridge penalty on a note's factor
	RaterLambdaI float64 // ridge penalty on a rater's intercept
	RaterLambdaF float64 // ridge penalty on a rater's factor
	HelpfulMin   float64 // shown when intercept >= HelpfulMin ...
	MaxFactor    float64 // ... and |factor| < MaxFactor
	NotHelpfulMax float64 // not helpful when intercept <= NotHelpfulMax - 0.8|factor|
}

// XRule returns a model with X's published thresholds.
func XRule(mu, lambdaI, lambdaF float64) Model {
	return Model{Mu: mu, LambdaI: lambdaI, LambdaF: lambdaF, RaterLambdaI: lambdaI, RaterLambdaF: lambdaF,
		HelpfulMin: XHelpfulIntercept, MaxFactor: XMaxHelpfulFactor, NotHelpfulMax: XNotHelpfulIntercept}
}

// Sums are the sufficient statistics of one side's ratings with the other side fixed.
// For a note: x = rater factor, y = rating - Mu - rater intercept.
// For a rater: x = note factor,  y = rating - Mu - note intercept.
type Sums struct {
	N   int
	SX  float64
	SXX float64
	SY  float64
	SXY float64
}

// Add one observation.
func (s *Sums) Add(x, y float64) {
	s.N++
	s.SX += x
	s.SXX += x * x
	s.SY += y
	s.SXY += x * y
}

// Remove one observation that was added before with the same x and y.
func (s *Sums) Remove(x, y float64) {
	if s.N == 0 {
		panic("bridging: remove from empty sums")
	}
	s.N--
	s.SX -= x
	s.SXX -= x * x
	s.SY -= y
	s.SXY -= x * y
	if s.N == 0 { // clear float dust
		*s = Sums{}
	}
}

// Solve returns the intercept and factor that minimise
//
//	Σ (y - intercept - x·factor)² + LambdaI·intercept² + LambdaF·factor²
//
// by solving the 2×2 normal equations
//
//	[N+λi   SX    ] [intercept]   [SY ]
//	[SX     SXX+λf] [factor   ] = [SXY]
func (m Model) Solve(s Sums) (intercept, factor float64) {
	return solve(s, m.LambdaI, m.LambdaF)
}

// SolveRater is Solve with the rater penalties: it places a rater from the notes they rated.
func (m Model) SolveRater(s Sums) (intercept, factor float64) {
	return solve(s, m.RaterLambdaI, m.RaterLambdaF)
}

func solve(s Sums, li, lf float64) (intercept, factor float64) {
	a := float64(s.N) + li
	b := s.SX
	d := s.SXX + lf
	det := a*d - b*b
	if det <= 0 { // only possible with zero penalties and no data
		return 0, 0
	}
	intercept = (s.SY*d - b*s.SXY) / det
	factor = (a*s.SXY - b*s.SY) / det
	return intercept, factor
}

// Classify applies the status rule. "Not helpful" wins if both parts match.
func (m Model) Classify(n int, intercept, factor float64) Status {
	if n < MinRatings {
		return NeedsMoreRatings
	}
	f := math.Abs(factor)
	if intercept <= m.NotHelpfulMax-NotHelpfulFactorSlope*f {
		return CurrentlyNotHelpful
	}
	if intercept >= m.HelpfulMin && f < m.MaxFactor {
		return CurrentlyHelpful
	}
	return NeedsMoreRatings
}

// Score solves and classifies in one call.
func (m Model) Score(s Sums) (intercept, factor float64, st Status) {
	intercept, factor = m.Solve(s)
	return intercept, factor, m.Classify(s.N, intercept, factor)
}

// GapToShown is how much the intercept must still rise for the note to be shown
// (0 when it already clears the intercept bar).
func (m Model) GapToShown(intercept float64) float64 {
	if intercept >= m.HelpfulMin {
		return 0
	}
	return m.HelpfulMin - intercept
}

// Fmt2 formats a float with 2 decimals for pages.
func Fmt2(v float64) string {
	return strconv.FormatFloat(v, 'f', 2, 64)
}

// Fmt formats a float with 3 decimals for pages.
func Fmt(v float64) string {
	return strconv.FormatFloat(v, 'f', 3, 64)
}
