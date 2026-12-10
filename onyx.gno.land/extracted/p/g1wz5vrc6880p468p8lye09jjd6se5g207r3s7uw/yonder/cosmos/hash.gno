package cosmos

// Seed fixes this universe. Change it and every star moves.
const Seed uint64 = 0x594F4E444552 // "YONDER" in ASCII

const golden uint64 = 0x9E3779B97F4A7C15 // 2^64 / phi, the usual splitmix step

// mix64 is the splitmix64 finalizer: it scrambles 64 bits so that inputs
// differing by a single bit give unrelated outputs. Multiplication wraps around
// on overflow, identically in Go and Gno.
func mix64(z uint64) uint64 {
	z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ^ (z >> 27)) * 0x94D049BB133111EB
	return z ^ (z >> 31)
}

// cellHash gives the 64-bit fingerprint of cell (x, y) for one purpose (salt).
// It is three mixing rounds: salt, then column, then row. Scans over many
// cells reuse the first two rounds (see hashColumn and hashCell), which gives
// exactly the same fingerprints for about a third of the gas.
func cellHash(x, y int64, salt uint64) uint64 {
	return hashCell(hashColumn(mix64(Seed^salt), x), y)
}

// Precomputed first rounds for the two streams scans need.
var (
	rootExists = mix64(Seed ^ saltExists)
	rootStar   = mix64(Seed ^ saltStar)
)

func hashColumn(root uint64, x int64) uint64 { return mix64(root ^ (uint64(x) + golden)) }

func hashCell(column uint64, y int64) uint64 { return mix64(column ^ (uint64(y) + golden)) }

// rng is a tiny deterministic generator (splitmix64) seeded from a cell hash.
type rng struct{ s uint64 }

func newRng(seed uint64) *rng { return &rng{s: seed} }

func (r *rng) next() uint64 {
	r.s += golden
	return mix64(r.s)
}

// intn returns a number in [0, n). The modulo bias is below 1e-15 for our n.
func (r *rng) intn(n uint64) uint64 {
	if n == 0 {
		return 0
	}
	return r.next() % n
}

// between returns a number in [lo, hi].
func (r *rng) between(lo, hi int64) int64 {
	if hi <= lo {
		return lo
	}
	return lo + int64(r.intn(uint64(hi-lo+1)))
}

// percent returns true with probability p/100.
func (r *rng) percent(p uint64) bool {
	return r.intn(100) < p
}

// Noise returns a deterministic pseudo-random number for cell (x, y) and
// index i. Renderers use it for decoration (background stars and the like)
// without touching the streams that define the universe itself.
func Noise(x, y int64, i uint64) uint64 {
	return mix64(cellHash(x, y, 1000+i))
}
