package crucible

import (
	"math"
	"strconv"
)

// RNG is a deterministic SplitMix64 pseudorandom number generator designed
// specifically for reproducible property-based fuzzing inside GnoVM.
// Given the same initial seed, every generated value and action trace is
// bit-for-bit identical across all Gno nodes and local `gno test` runs.
type RNG struct {
	state uint64
	step  int
}

// NewRNG creates a deterministic generator seeded by seed.
func NewRNG(seed uint64) *RNG {
	if seed == 0 {
		seed = 0x9e3779b97f4a7c15
	}
	return &RNG{state: seed}
}

// NextUint64 advances the SplitMix64 state and returns the next 64-bit word.
func (r *RNG) NextUint64() uint64 {
	r.step++
	r.state += 0x9e3779b97f4a7c15
	z := r.state
	z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ^ (z >> 27)) * 0x94d049bb133111eb
	return z ^ (z >> 31)
}

// Bool returns a deterministic pseudorandom boolean.
func (r *RNG) Bool() bool {
	return (r.NextUint64() & 1) == 1
}

// Intn returns a value in [0, n). Panics if n <= 0.
func (r *RNG) Intn(n int) int {
	if n <= 0 {
		panic("crucible: Intn argument must be > 0")
	}
	return int(r.NextUint64() % uint64(n))
}

// Int64Range returns a value in [min, max] inclusive, with boundary-biased
// sampling so edge cases (0, 1, -1, min, max) are systematically probed first.
func (r *RNG) Int64Range(min, max int64) int64 {
	if min > max {
		panic("crucible: Int64Range min > max")
	}
	if min == max {
		return min
	}
	// Probe high-value smart-contract boundary values on early steps or 15% of draws.
	draw := r.NextUint64()
	if r.step <= 8 || (draw%20) < 3 {
		candidates := boundaryInt64s(min, max)
		if len(candidates) > 0 {
			return candidates[int(draw%uint64(len(candidates)))]
		}
	}
	span := uint64(max - min)
	if span == math.MaxUint64 {
		return int64(r.NextUint64())
	}
	return min + int64(r.NextUint64()%(span+1))
}

func boundaryInt64s(min, max int64) []int64 {
	raw := []int64{min, max, 0, 1, -1, 2, -2, 1000000, -1000000, min + 1, max - 1}
	out := make([]int64, 0, len(raw))
	for _, v := range raw {
		if v >= min && v <= max {
			out = append(out, v)
		}
	}
	return out
}

// CoinAmount generates realistic ugnot coin amounts including zero, 1 ugnot,
// dust, 1 GNOT (1_000_000 ugnot), and large balances up to maxAmount.
func (r *RNG) CoinAmount(maxAmount int64) int64 {
	if maxAmount <= 0 {
		return 0
	}
	draw := r.NextUint64()
	if (draw % 5) == 0 {
		edges := []int64{0, 1, 2, 100, 1000000, maxAmount / 2, maxAmount}
		pick := edges[int((draw>>3)%uint64(len(edges)))]
		if pick > maxAmount {
			return maxAmount
		}
		return pick
	}
	return r.Int64Range(0, maxAmount)
}

// ASCIIString generates a deterministic printable ASCII string of length [minLen, maxLen],
// occasionally emitting adversarial characters (slashes, quotes, colons, empty strings).
func (r *RNG) ASCIIString(minLen, maxLen int) string {
	if minLen < 0 || maxLen < minLen {
		panic("crucible: invalid string length bounds")
	}
	const alphabet = "abcdefghijklmnopqrstuvwxyz0123456789_-/:.|@# "
	targetLen := minLen
	if maxLen > minLen {
		targetLen = minLen + r.Intn(maxLen-minLen+1)
	}
	if targetLen == 0 {
		return ""
	}
	buf := make([]byte, targetLen)
	for i := 0; i < targetLen; i++ {
		buf[i] = alphabet[r.Intn(len(alphabet))]
	}
	return string(buf)
}

// DefaultActors returns a canonical pool of deterministic bech32-like Gno test
// addresses (owner, alice, bob, charlie, attacker) for multi-actor stateful fuzzing.
func DefaultActors() []address {
	return []address{
		address("g1owner000000000000000000000000000000001"),
		address("g1alice000000000000000000000000000000002"),
		address("g1bob00000000000000000000000000000000003"),
		address("g1charl000000000000000000000000000000004"),
		address("g1attck000000000000000000000000000000005"),
	}
}

// PickActor chooses a deterministic actor address from the provided pool.
func (r *RNG) PickActor(actors []address) address {
	if len(actors) == 0 {
		actors = DefaultActors()
	}
	return actors[r.Intn(len(actors))]
}

// FormatInt64 formats an int64 cleanly without fmt dependency.
func FormatInt64(v int64) string {
	return strconv.FormatInt(v, 10)
}
