// Package trace commits to a Game of Life computation and checks fraud
// proofs against that commitment.
//
// A trace of G generations is the list of boards B0 (the seed) .. BG.
// Each board is hashed into a leaf that also binds its generation index:
//
//	leaf(i) = SHA-256(0x00 || "falsis/life/v1" || uint64be(i) || B_i)
//	node    = SHA-256(0x01 || left || right)
//	pad     = SHA-256(0x02 || "falsis/life/v1" || "pad")
//
// The G+1 leaves are padded with `pad` up to the next power of two and
// folded into a binary Merkle tree. The distinct prefixes (domain
// separation) make a leaf impossible to pass off as a node or as padding,
// and the index inside the leaf makes a board from generation i useless as
// a proof for any other generation.
//
// One-step fraud proof: if the trace claims B_i at generation i, but
// Step(B_{i-1}) != B_i, anyone holding B_{i-1} and the two Merkle paths can
// prove it. The verifier recomputes exactly one generation.
package trace

import (
	"crypto/sha256"

	"gno.land/p/g194dl0jcucqzqmzlzvhm9vpwq6lev5kn7hxcvpz/falsis/life"
)

const (
	// Domain separates Falsis hashes from every other use of SHA-256.
	Domain = "falsis/life/v1"
	// MaxGenerations bounds the trace length (tree depth 13).
	MaxGenerations = 4096
	// HashHexLen is the hex length of one hash.
	HashHexLen = 64
)

// Hash is a SHA-256 digest.
type Hash [32]byte

// Hex returns the lowercase hex encoding.
func (h Hash) Hex() string { return life.EncodeHex(h[:]) }

// ParseHash decodes a 64-char hex hash.
func ParseHash(s string) (Hash, error) {
	var h Hash
	if len(s) != HashHexLen {
		return h, life.DecodeErr("trace: hash must be 64 hex chars")
	}
	p, err := life.DecodeHex(s)
	if err != nil {
		return h, err
	}
	copy(h[:], p)
	return h, nil
}

func appendU64(buf []byte, v uint64) []byte {
	for i := 7; i >= 0; i-- {
		buf = append(buf, byte(v>>(uint(i)*8)))
	}
	return buf
}

// LeafHash hashes board b as generation gen.
func LeafHash(gen int, b life.Board) Hash {
	buf := make([]byte, 0, 1+len(Domain)+8+life.ByteLen)
	buf = append(buf, 0x00)
	buf = append(buf, Domain...)
	buf = appendU64(buf, uint64(gen))
	buf = append(buf, b.Bytes()...)
	return Hash(sha256.Sum256(buf))
}

func nodeHash(l, r Hash) Hash {
	buf := make([]byte, 0, 65)
	buf = append(buf, 0x01)
	buf = append(buf, l[:]...)
	buf = append(buf, r[:]...)
	return Hash(sha256.Sum256(buf))
}

// PadLeaf fills the unused leaves of the last power of two.
func PadLeaf() Hash {
	buf := make([]byte, 0, 1+len(Domain)+3)
	buf = append(buf, 0x02)
	buf = append(buf, Domain...)
	buf = append(buf, "pad"...)
	return Hash(sha256.Sum256(buf))
}

// Depth is the Merkle tree depth for a trace of gens generations
// (gens+1 leaves rounded up to a power of two).
func Depth(gens int) int {
	leaves := gens + 1
	d := 0
	for (1 << uint(d)) < leaves {
		d++
	}
	return d
}

// ValidGens reports whether gens is an accepted trace length.
func ValidGens(gens int) bool { return gens >= 1 && gens <= MaxGenerations }

func padded(leaves []Hash, depth int) []Hash {
	n := 1 << uint(depth)
	level := make([]Hash, n)
	copy(level, leaves)
	pad := PadLeaf()
	for i := len(leaves); i < n; i++ {
		level[i] = pad
	}
	return level
}

// Root folds the leaves of a trace into its Merkle root.
func Root(leaves []Hash) Hash {
	level := padded(leaves, Depth(len(leaves)-1))
	for len(level) > 1 {
		next := make([]Hash, len(level)/2)
		for i := range next {
			next[i] = nodeHash(level[2*i], level[2*i+1])
		}
		level = next
	}
	return level[0]
}

// Proof returns the sibling path, bottom-up, for leaf index.
func Proof(leaves []Hash, index int) []Hash {
	depth := Depth(len(leaves) - 1)
	level := padded(leaves, depth)
	path := make([]Hash, 0, depth)
	for len(level) > 1 {
		path = append(path, level[index^1])
		next := make([]Hash, len(level)/2)
		for i := range next {
			next[i] = nodeHash(level[2*i], level[2*i+1])
		}
		level = next
		index /= 2
	}
	return path
}

// VerifyLeaf checks that leaf sits at index in a tree for gens generations.
func VerifyLeaf(root, leaf Hash, index, gens int, path []Hash) bool {
	if !ValidGens(gens) || index < 0 || index > gens {
		return false
	}
	if len(path) != Depth(gens) {
		return false
	}
	h := leaf
	for _, sib := range path {
		if index%2 == 0 {
			h = nodeHash(h, sib)
		} else {
			h = nodeHash(sib, h)
		}
		index /= 2
	}
	return h == root
}

// EncodePath concatenates a path as hex (64 chars per hash).
func EncodePath(path []Hash) string {
	out := ""
	for _, h := range path {
		out += h.Hex()
	}
	return out
}

// ParsePath decodes a path that must contain exactly depth hashes.
func ParsePath(s string, depth int) ([]Hash, error) {
	if len(s) != depth*HashHexLen {
		return nil, life.DecodeErr("trace: path must be " + itoa(depth) + " hashes")
	}
	path := make([]Hash, depth)
	for i := 0; i < depth; i++ {
		h, err := ParseHash(s[i*HashHexLen : (i+1)*HashHexLen])
		if err != nil {
			return nil, err
		}
		path[i] = h
	}
	return path, nil
}

// VerifyEndpoints checks that the seed is generation 0 and the final board
// is generation gens of the committed trace. A claim cannot be opened
// unless both ends are bound to its root.
func VerifyEndpoints(root Hash, gens int, seed, final life.Board, seedPath, finalPath []Hash) error {
	if !ValidGens(gens) {
		return life.DecodeErr("trace: generations out of range")
	}
	if !VerifyLeaf(root, LeafHash(0, seed), 0, gens, seedPath) {
		return life.DecodeErr("trace: seed is not generation 0 of this root")
	}
	if !VerifyLeaf(root, LeafHash(gens, final), gens, gens, finalPath) {
		return life.DecodeErr("trace: final board is not the last generation of this root")
	}
	return nil
}

// VerifyFraud checks a one-step fraud proof for the transition into
// generation gen. prev must be the committed board at gen-1 (proved by
// prevPath); claimed is the committed leaf at gen (proved by claimedPath).
// It returns the board the chain computed when fraud IS proven, and an
// error when the proof is malformed or the transition is actually correct.
func VerifyFraud(root Hash, gens, gen int, prev life.Board, prevPath []Hash, claimed Hash, claimedPath []Hash) (life.Board, error) {
	var none life.Board
	if !ValidGens(gens) || gen < 1 || gen > gens {
		return none, life.DecodeErr("trace: generation out of range")
	}
	if !VerifyLeaf(root, LeafHash(gen-1, prev), gen-1, gens, prevPath) {
		return none, life.DecodeErr("trace: previous board is not in the trace")
	}
	if !VerifyLeaf(root, claimed, gen, gens, claimedPath) {
		return none, life.DecodeErr("trace: claimed leaf is not in the trace")
	}
	computed := life.Step(prev)
	if LeafHash(gen, computed) == claimed {
		return none, life.DecodeErr("trace: transition is correct, no fraud")
	}
	return computed, nil
}

func itoa(v int) string {
	if v == 0 {
		return "0"
	}
	s := ""
	neg := v < 0
	if neg {
		v = -v
	}
	for v > 0 {
		s = string(rune('0'+v%10)) + s
		v /= 10
	}
	if neg {
		s = "-" + s
	}
	return s
}
