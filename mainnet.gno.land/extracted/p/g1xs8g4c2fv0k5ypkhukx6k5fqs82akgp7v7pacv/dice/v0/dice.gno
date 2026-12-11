// Package dice rolls tabletop dice ("2d6+1") from a seed, in a way anyone
// can re-check without Gno.
//
// Every die is derived on its own:
//
//	h := sha256(seed || ":" || index || ":" || attempt)   // index and attempt in ASCII decimal
//	v := first 8 bytes of h, big-endian uint64
//	if v is in the biased tail (v >= limit) try the next attempt
//	face := v % sides + 1
//
// So a roll can be recomputed in one line of Python:
//
//	int.from_bytes(hashlib.sha256(seed + b":0:0").digest()[:8], "big") % 6 + 1
//
// The package holds no state and never panics on bad input: it returns errors.
package dice

import (
	"crypto/sha256"
	"errors"
	"strconv"
	"strings"
)

// Limits on what a notation may ask for. They keep every roll cheap.
const (
	MaxCount    = 20
	MaxSides    = 100
	MaxModifier = 100
	maxAttempts = 8
)

var (
	ErrEmptyNotation = errors.New("dice: empty notation")
	ErrBadNotation   = errors.New("dice: notation must look like 2d6, d20 or 3d8+2")
	ErrBadCount      = errors.New("dice: count must be between 1 and 20")
	ErrBadSides      = errors.New("dice: sides must be between 2 and 100")
	ErrBadModifier   = errors.New("dice: modifier must be between -100 and 100")
	ErrEmptySeed     = errors.New("dice: seed must not be empty")
)

// Spec is a parsed dice notation.
type Spec struct {
	Count    int
	Sides    int
	Modifier int
}

// String formats the spec back to canonical notation, e.g. "2d6+1".
func (s Spec) String() string {
	out := strconv.Itoa(s.Count) + "d" + strconv.Itoa(s.Sides)
	if s.Modifier > 0 {
		out += "+" + strconv.Itoa(s.Modifier)
	} else if s.Modifier < 0 {
		out += strconv.Itoa(s.Modifier)
	}
	return out
}

// Result is one roll: every face, the modifier and the total.
type Result struct {
	Spec  Spec
	Faces []int
	Total int
}

// String formats a result as "2d6+1 → [3 5] +1 = 9".
func (r Result) String() string {
	var b strings.Builder
	b.WriteString(r.Spec.String())
	b.WriteString(" → [")
	for i, f := range r.Faces {
		if i > 0 {
			b.WriteString(" ")
		}
		b.WriteString(strconv.Itoa(f))
	}
	b.WriteString("]")
	if r.Spec.Modifier != 0 {
		if r.Spec.Modifier > 0 {
			b.WriteString(" +")
		} else {
			b.WriteString(" ")
		}
		b.WriteString(strconv.Itoa(r.Spec.Modifier))
	}
	b.WriteString(" = ")
	b.WriteString(strconv.Itoa(r.Total))
	return b.String()
}

// Parse reads notation such as "d20", "2d6", "3d8+2" or "1d4-1".
func Parse(notation string) (Spec, error) {
	n := strings.ToLower(strings.TrimSpace(notation))
	if n == "" {
		return Spec{}, ErrEmptyNotation
	}
	d := strings.Index(n, "d")
	if d < 0 {
		return Spec{}, ErrBadNotation
	}
	count := 1
	if d > 0 {
		c, err := strconv.Atoi(n[:d])
		if err != nil {
			return Spec{}, ErrBadNotation
		}
		count = c
	}
	rest := n[d+1:]
	mod := 0
	if i := strings.IndexAny(rest, "+-"); i >= 0 {
		m, err := strconv.Atoi(rest[i:])
		if err != nil {
			return Spec{}, ErrBadNotation
		}
		mod = m
		rest = rest[:i]
	}
	sides, err := strconv.Atoi(rest)
	if err != nil {
		return Spec{}, ErrBadNotation
	}
	s := Spec{Count: count, Sides: sides, Modifier: mod}
	return s, s.Validate()
}

// Validate checks a spec against the package limits.
func (s Spec) Validate() error {
	if s.Count < 1 || s.Count > MaxCount {
		return ErrBadCount
	}
	if s.Sides < 2 || s.Sides > MaxSides {
		return ErrBadSides
	}
	if s.Modifier < -MaxModifier || s.Modifier > MaxModifier {
		return ErrBadModifier
	}
	return nil
}

// Roll parses notation and rolls it from seed.
func Roll(seed []byte, notation string) (Result, error) {
	s, err := Parse(notation)
	if err != nil {
		return Result{}, err
	}
	return RollSpec(seed, s)
}

// RollSpec rolls an already parsed spec. Die i uses index i.
func RollSpec(seed []byte, s Spec) (Result, error) {
	if err := s.Validate(); err != nil {
		return Result{}, err
	}
	if len(seed) == 0 {
		return Result{}, ErrEmptySeed
	}
	faces := make([]int, s.Count)
	total := s.Modifier
	for i := 0; i < s.Count; i++ {
		faces[i] = Die(seed, i, s.Sides)
		total += faces[i]
	}
	return Result{Spec: s, Faces: faces, Total: total}, nil
}

// Die returns face index (0-based die number) of a die with the given
// number of sides, between 1 and sides. It returns 0 if sides < 1.
func Die(seed []byte, index int, sides int) int {
	if sides < 1 {
		return 0
	}
	n := uint64(sides)
	// limit is the largest multiple of n that fits; values at or above it
	// would make low faces slightly more likely, so they are re-drawn.
	limit := ^uint64(0) - (^uint64(0) % n)
	prefix := string(seed) + ":" + strconv.Itoa(index) + ":"
	var v uint64
	for attempt := 0; attempt < maxAttempts; attempt++ {
		h := sha256.Sum256([]byte(prefix + strconv.Itoa(attempt)))
		v = beUint64(h[:8])
		if v < limit {
			break
		}
	}
	return int(v%n) + 1
}

// Seed hashes labelled parts into a 32-byte seed:
// sha256(part0 || "|" || part1 || "|" || ...).
func Seed(parts ...string) []byte {
	h := sha256.Sum256([]byte(strings.Join(parts, "|")))
	return h[:]
}

// Sub derives an independent seed for one purpose ("tie", "check", ...)
// from a parent seed: sha256(parent || "/" || tag).
func Sub(parent []byte, tag string) []byte {
	h := sha256.Sum256([]byte(string(parent) + "/" + tag))
	return h[:]
}

// Hex returns the lowercase hex form of b, for display and verification.
func Hex(b []byte) string {
	const digits = "0123456789abcdef"
	out := make([]byte, len(b)*2)
	for i, c := range b {
		out[i*2] = digits[c>>4]
		out[i*2+1] = digits[c&0x0f]
	}
	return string(out)
}

func beUint64(b []byte) uint64 {
	var v uint64
	for i := 0; i < 8; i++ {
		v = v<<8 | uint64(b[i])
	}
	return v
}
