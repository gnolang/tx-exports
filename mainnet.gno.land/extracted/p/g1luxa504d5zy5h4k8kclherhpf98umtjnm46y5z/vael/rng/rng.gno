// Package rng is the kingdom's random number generator: a mulberry32, stepped
// in 32-bit whole numbers. The browser runs the same generator
// (web/src/games/seeded.ts), so a seed gives the same rolls on both sides.
package rng

// Rand is a mulberry32 generator. The zero value is seeded with 0.
type Rand struct {
	a uint32
}

// New returns a generator seeded with seed.
func New(seed uint32) *Rand {
	return &Rand{a: seed}
}

// Next returns the next whole number in [0, 2^32).
func (r *Rand) Next() uint32 {
	r.a += 0x6d2b79f5
	t := r.a
	t = (t ^ (t >> 15)) * (t | 1)
	t ^= t + (t^(t>>7))*(t|61)
	return t ^ (t >> 14)
}

// Int returns a whole number in [0, n): floor(Next() * n / 2^32).
// It is exact for any n below 2^32.
func (r *Rand) Int(n uint32) uint32 {
	return uint32((uint64(r.Next()) * uint64(n)) >> 32)
}

// Chance reports true with pct percent odds.
func (r *Rand) Chance(pct uint32) bool {
	return uint64(r.Next())*100 < uint64(pct)<<32
}
