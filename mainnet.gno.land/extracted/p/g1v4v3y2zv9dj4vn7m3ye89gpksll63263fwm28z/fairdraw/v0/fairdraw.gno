// Package fairdraw turns 32 bytes of verified randomness and a frozen list of
// entries into one reproducible order: winners first, then the waitlist.
//
// It is plain SHA-256 and integer math, with no Gno-only or Go-only calls, so
// the same file runs on-chain and in the off-chain verifier (see /verify) and
// gives the same result byte for byte.
//
// How a draw works:
//
//  1. EntriesHash commits to the frozen entry list, in registration order.
//  2. Seed mixes the randomness with a domain tag, the round id and that hash,
//     so one beacon can serve many rounds without them sharing a result.
//  3. Order runs a Fisher-Yates shuffle driven by a SHA-256 counter stream,
//     with rejection sampling so every position is exactly uniform.
//
// Rule for callers: freeze the entries before the randomness exists.
package fairdraw

import "crypto/sha256"

// Domain separates fairdraw seeds from any other use of the same randomness.
const Domain = "fairdraw/v1"

// MaxEntries bounds the work of one draw.
const MaxEntries = 2000

// EntriesHash commits to the entry list, in order. Every entry is
// length-prefixed, so ["ab", "c"] and ["a", "bc"] hash differently.
func EntriesHash(entries []string) [32]byte {
	buf := make([]byte, 0, len(Domain)+9+56*len(entries))
	buf = append(buf, Domain...)
	buf = append(buf, 0)
	buf = appendUint64(buf, uint64(len(entries)))
	for _, e := range entries {
		buf = appendUint64(buf, uint64(len(e)))
		buf = append(buf, e...)
	}
	return sha256.Sum256(buf)
}

// Seed binds the randomness to one round and one entry list.
func Seed(randomness [32]byte, roundID string, entriesHash [32]byte) [32]byte {
	buf := make([]byte, 0, len(Domain)+9+len(roundID)+64)
	buf = append(buf, Domain...)
	buf = append(buf, 0)
	buf = appendUint64(buf, uint64(len(roundID)))
	buf = append(buf, roundID...)
	buf = append(buf, entriesHash[:]...)
	buf = append(buf, randomness[:]...)
	return sha256.Sum256(buf)
}

// Stream is a deterministic source of uint64 values:
// block k = SHA-256(seed || uint64_be(k)), read as four big-endian uint64s.
type Stream struct {
	seed    [32]byte
	counter uint64
	block   [32]byte
	pos     int
}

// NewStream starts a stream at block 0.
func NewStream(seed [32]byte) *Stream {
	return &Stream{seed: seed, pos: 32}
}

// Uint64 returns the next 64 bits of the stream.
func (s *Stream) Uint64() uint64 {
	if s.pos >= 32 {
		buf := make([]byte, 0, 40)
		buf = append(buf, s.seed[:]...)
		buf = appendUint64(buf, s.counter)
		s.block = sha256.Sum256(buf)
		s.counter++
		s.pos = 0
	}
	v := beUint64(s.block[s.pos : s.pos+8])
	s.pos += 8
	return v
}

// Below returns a uniform value in [0, n). Values under 2^64 mod n are
// rejected and redrawn, so there is no modulo bias.
func (s *Stream) Below(n uint64) uint64 {
	if n == 0 {
		panic("fairdraw: Below(0)")
	}
	threshold := (^uint64(0) - n + 1) % n // = 2^64 mod n
	for {
		v := s.Uint64()
		if v >= threshold {
			return v % n
		}
	}
}

// Order returns a permutation of 0..n-1 (Fisher-Yates, last index first).
func Order(seed [32]byte, n int) []int {
	if n < 0 || n > MaxEntries {
		panic("fairdraw: entry count out of range")
	}
	idx := make([]int, n)
	for i := range idx {
		idx[i] = i
	}
	s := NewStream(seed)
	for i := n - 1; i > 0; i-- {
		j := int(s.Below(uint64(i + 1)))
		idx[i], idx[j] = idx[j], idx[i]
	}
	return idx
}

// Result is the outcome of a draw.
type Result struct {
	Seed    [32]byte
	Ordered []string // every entry; the first Slots are the winners
	Slots   int
}

// Winners returns the first Slots entries of the order.
func (r Result) Winners() []string {
	if r.Slots >= len(r.Ordered) {
		return r.Ordered
	}
	return r.Ordered[:r.Slots]
}

// Waitlist returns the rest of the order, in queue order.
func (r Result) Waitlist() []string {
	if r.Slots >= len(r.Ordered) {
		return nil
	}
	return r.Ordered[r.Slots:]
}

// Draw orders the entries for a round. slots must be at least 1.
func Draw(randomness [32]byte, roundID string, entries []string, slots int) Result {
	if slots < 1 {
		panic("fairdraw: slots must be at least 1")
	}
	seed := Seed(randomness, roundID, EntriesHash(entries))
	perm := Order(seed, len(entries))
	ordered := make([]string, len(entries))
	for i, p := range perm {
		ordered[i] = entries[p]
	}
	return Result{Seed: seed, Ordered: ordered, Slots: slots}
}

func appendUint64(b []byte, v uint64) []byte {
	return append(b,
		byte(v>>56), byte(v>>48), byte(v>>40), byte(v>>32),
		byte(v>>24), byte(v>>16), byte(v>>8), byte(v))
}

func beUint64(b []byte) uint64 {
	var v uint64
	for _, c := range b {
		v = v<<8 | uint64(c)
	}
	return v
}
