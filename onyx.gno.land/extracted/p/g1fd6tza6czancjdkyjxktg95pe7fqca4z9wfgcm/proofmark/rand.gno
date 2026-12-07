package proofmark

// Rand is a small deterministic random source (SplitMix64). The same seed
// always yields the same sequence, so a failing run can be replayed exactly
// from the seed printed in its report. It is not suitable for anything that
// needs unpredictability.
type Rand struct {
	state uint64
}

// NewRand returns a source that starts from seed.
func NewRand(seed uint64) *Rand {
	return &Rand{state: seed}
}

// Uint64 returns the next value of the sequence.
func (r *Rand) Uint64() uint64 {
	r.state += 0x9e3779b97f4a7c15
	z := r.state
	z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ^ (z >> 27)) * 0x94d049bb133111eb
	return z ^ (z >> 31)
}

// Intn returns a value in [0, n). It panics when n is not positive.
func (r *Rand) Intn(n int) int {
	if n <= 0 {
		panic("proofmark: Intn needs n > 0")
	}
	return int(r.Uint64() % uint64(n))
}

// Int64Range returns a value in [lo, hi], both ends included.
// It panics when lo is greater than hi.
func (r *Rand) Int64Range(lo, hi int64) int64 {
	if lo > hi {
		panic("proofmark: Int64Range needs lo <= hi")
	}
	// Unsigned subtraction gives hi-lo without signed overflow, even for the
	// full int64 range, where span wraps to zero.
	span := uint64(hi) - uint64(lo) + 1
	if span == 0 {
		return int64(r.Uint64())
	}
	return int64(uint64(lo) + r.Uint64()%span)
}
