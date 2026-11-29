package tavernbrawl

import (
	"chain/runtime"
	"crypto/sha256"
	"math/rand"
	"strconv"
	"time"
)

// On-chain randomness, honestly:
//
// Gno has no VRF / block-hash randomness exposed to realms, and every value a
// realm can read (height, block time, caller, chain ID) is known to the
// caller or the block proposer. So this is *pseudo*-randomness: it is
// deterministic (every validator computes the same thing) and unique per
// call, but a determined player could predict or grind it.
//
// That is acceptable for a game demo: stats are cosmetic-ish, and battles are
// recorded with their seed so anyone can re-verify them. A future upgrade path
// is commit-reveal (both players commit a secret hash, then reveal) if
// stakes ever get real.
//
// entropy is a running hash chain: each draw mixes the previous state with the
// current block context, so two calls in the same block still differ.
var (
	entropy    [32]byte
	entropyCtr uint64
)

// nextSeed mixes the hash-chain state with block context and the caller,
// advances the chain and returns a 64-bit seed.
func nextSeed(caller address, salt string) uint64 {
	entropyCtr++
	buf := make([]byte, 0, 160)
	buf = append(buf, entropy[:]...)
	buf = append(buf, runtime.ChainID()...)
	buf = append(buf, strconv.FormatInt(runtime.ChainHeight(), 10)...)
	buf = append(buf, strconv.FormatInt(time.Now().UnixNano(), 10)...)
	buf = append(buf, caller.String()...)
	buf = append(buf, salt...)
	buf = append(buf, strconv.FormatUint(entropyCtr, 10)...)
	entropy = sha256.Sum256(buf)
	return bytesToUint64(entropy[:8])
}

// newRNG returns a deterministic PRNG for a given seed. math/rand in Gno is a
// port of Go's math/rand/v2 (use IntN, not the v1 Intn).
func newRNG(seed uint64) *rand.Rand {
	return rand.New(rand.NewPCG(seed, seed^0x9E3779B97F4A7C15))
}

func bytesToUint64(b []byte) uint64 {
	var v uint64
	for i := 0; i < 8 && i < len(b); i++ {
		v = v<<8 | uint64(b[i])
	}
	return v
}
