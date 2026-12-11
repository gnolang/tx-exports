// Package brier scores yes/no forecasts with the Brier score, using
// integers only.
//
// A forecast is a whole-number probability from 0 to 100 that the answer is
// yes. Its Brier score is the squared distance between that probability and
// what happened (1 for yes, 0 for no). Scores here are in basis points: 0 is
// a perfect forecast, 2500 is what a 50% forecast always earns, and 10000 is
// a forecast that was certain and wrong. Lower is better.
//
// A Record collects scored forecasts for one forecaster: how many, the mean
// score, the skill against always saying 50%, and a calibration table that
// compares how sure the forecaster was with how often they were right.
package brier

// Buckets is the number of calibration buckets. Bucket i holds forecasts
// from 10*i to 10*i+9 percent; 100 percent falls in the last bucket.
const Buckets = 10

// Coinflip is the score of a 50% forecast, whatever the outcome.
const Coinflip = 2500

// Score returns the Brier score of one forecast in basis points.
// It panics if pct is outside 0 to 100.
func Score(pct int, yes bool) int {
	checkPct(pct)
	d := pct
	if yes {
		d = 100 - pct
	}
	return d * d
}

// BucketOf returns the calibration bucket of a forecast.
func BucketOf(pct int) int {
	checkPct(pct)
	if pct == 100 {
		return Buckets - 1
	}
	return pct / 10
}

// Bucket summarises the forecasts that fell in one calibration bucket.
type Bucket struct {
	N      int // forecasts in this bucket
	Yes    int // how many of them resolved yes
	PctSum int // sum of the forecast probabilities, for the average
}

// AvgPct is the average forecast in the bucket, rounded, or -1 if empty.
func (b Bucket) AvgPct() int {
	if b.N == 0 {
		return -1
	}
	return divRound(b.PctSum, b.N)
}

// YesPct is how often the bucket's questions resolved yes, in whole
// percent, rounded, or -1 if empty.
func (b Bucket) YesPct() int {
	if b.N == 0 {
		return -1
	}
	return divRound(b.Yes*100, b.N)
}

// Record is a forecaster's scored history. The zero value is ready to use.
type Record struct {
	N       int // scored forecasts
	Sum     int // sum of their Brier scores, in basis points
	Buckets [Buckets]Bucket
}

// Add scores one forecast and adds it to the record. It returns the score.
func (r *Record) Add(pct int, yes bool) int {
	s := Score(pct, yes)
	r.N++
	r.Sum += s
	b := &r.Buckets[BucketOf(pct)]
	b.N++
	b.PctSum += pct
	if yes {
		b.Yes++
	}
	return s
}

// Mean returns the mean Brier score in basis points, rounded, or -1 if the
// record is empty.
func (r *Record) Mean() int {
	if r.N == 0 {
		return -1
	}
	return divRound(r.Sum, r.N)
}

// Skill compares the record with always forecasting 50%, in whole percent:
// 100 is perfect, 0 is no better than a coin flip, and negative means worse.
// It returns 0 for an empty record.
func (r *Record) Skill() int {
	if r.N == 0 {
		return 0
	}
	// 100 * (1 - mean/2500), computed on the exact sum to avoid
	// rounding twice: 100 * (2500*N - Sum) / (2500*N).
	return divRound(100*(Coinflip*r.N-r.Sum), Coinflip*r.N)
}

func checkPct(pct int) {
	if pct < 0 || pct > 100 {
		panic("forecast must be between 0 and 100 percent")
	}
}

// divRound divides with rounding half away from zero. d must be positive.
func divRound(n, d int) int {
	if n >= 0 {
		return (n + d/2) / d
	}
	return -((-n + d/2) / d)
}
