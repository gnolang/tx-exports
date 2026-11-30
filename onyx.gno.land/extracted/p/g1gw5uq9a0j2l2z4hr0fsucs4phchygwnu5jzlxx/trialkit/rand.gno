package trialkit

// Rand is a tiny deterministic PRNG (splitmix64). Every validator gets the
// same numbers for the same seed, so a grading run is replayable, but the
// seed changes per submission so answers cannot be hard-coded.
type Rand struct {
	s uint64
}

// NewRand returns a generator for seed.
func NewRand(seed uint64) *Rand {
	return &Rand{s: seed}
}

// Next returns the next 64 random bits.
func (r *Rand) Next() uint64 {
	r.s += 0x9e3779b97f4a7c15
	z := r.s
	z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ^ (z >> 27)) * 0x94d049bb133111eb
	return z ^ (z >> 31)
}

// Intn returns a number in [0, n). n must be > 0.
func (r *Rand) Intn(n int) int {
	if n <= 0 {
		panic("trialkit: Intn needs n > 0")
	}
	return int(r.Next() % uint64(n))
}

// Pick returns a random element of xs.
func (r *Rand) Pick(xs []string) string {
	return xs[r.Intn(len(xs))]
}

// Seed hashes the parts (FNV-1a, 64-bit) into a seed.
func Seed(parts ...string) uint64 {
	var h uint64 = 14695981039346656037
	for _, p := range parts {
		for i := 0; i < len(p); i++ {
			h ^= uint64(p[i])
			h *= 1099511628211
		}
		h ^= 0xff
		h *= 1099511628211
	}
	return h
}
