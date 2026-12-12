package floorkit

import (
	"chain/runtime"
	"crypto/sha256"
	"strconv"
)

// Seed produces test inputs from sha256(block height | hero | floor id), so
// inputs differ per player, per floor and per block. A solution that
// hard-codes answers will not match.
type Seed struct {
	buf [32]byte
	pos int
}

// Words used to build readable test inputs (they show up in error messages).
var words = []string{
	"ada", "brim", "cask", "dusk", "ember", "fern", "gale", "hearth",
	"iron", "jade", "kiln", "lantern", "moss", "nook", "oak", "pike",
	"quill", "rune", "sage", "torch", "umber", "vale", "wick", "yarrow",
}

// NewSeed returns a seed for hero on floorID at the current block height.
func NewSeed(hero, floorID string) *Seed {
	return SeedFrom(strconv.FormatInt(runtime.ChainHeight(), 10) + "|" + hero + "|" + floorID)
}

// SeedFrom returns a seed for any message. Useful in tests.
func SeedFrom(msg string) *Seed {
	return &Seed{buf: sha256.Sum256([]byte(msg))}
}

// Byte returns the next pseudo-random byte. Every 32 bytes the buffer is
// hashed again.
func (s *Seed) Byte() byte {
	if s.pos == len(s.buf) {
		s.buf = sha256.Sum256(s.buf[:])
		s.pos = 0
	}
	b := s.buf[s.pos]
	s.pos++
	return b
}

// Intn returns a number in [0, n). n must be between 1 and 256.
func (s *Seed) Intn(n int) int {
	if n < 1 || n > 256 {
		panic("Intn: n must be in [1, 256]")
	}
	return int(s.Byte()) % n
}

// Word returns a short readable word.
func (s *Seed) Word() string { return words[s.Intn(len(words))] }

// Name returns a word followed by a number below 100, e.g. "moss42".
func (s *Seed) Name() string { return s.Word() + strconv.Itoa(s.Intn(100)) }
