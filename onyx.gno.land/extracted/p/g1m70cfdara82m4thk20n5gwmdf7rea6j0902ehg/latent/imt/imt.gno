// Package imt implements a fixed-depth Incremental Merkle Tree (IMT) optimized
// for Gno.land Storage Deposit and Onyx block gas limits (MaxGas = 3B).
//
// Two hash backends are provided:
//   - HashSHA256 (recommended for Onyx/mainnet): uses native crypto/sha256
//     truncated to 253 bits (< BN254 Fr modulus R), costing ~1M gas for a
//     depth-20 insert (~3000x under Onyx's 3B block gas limit).
//   - HashPoseidon (circomlib-compatible): uses pure-Gno Poseidon(2) from
//     gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/poseidon (~415M gas per hash in interpreted GnoVM),
//     suitable for shallow trees (depth <= 5) or future native Poseidon bindings.
package imt

import (
	"crypto/sha256"

	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/field"
	"gno.land/p/g1m70cfdara82m4thk20n5gwmdf7rea6j0902ehg/latent/poseidon"
)

const (
	DefaultDepth           = 20
	DefaultRootHistorySize = 30
	MaxDepth               = 30
)

// HashMode selects the internal Merkle node compression function.
type HashMode uint8

const (
	HashSHA256 HashMode = iota
	HashPoseidon
)

// HashSHA256Field computes SHA-256(a || b) and clears the top 3 bits so the
// 32-byte big-endian digest is always a canonical BN254 Fr scalar (< 2^253 < R).
func HashSHA256Field(a, b [32]byte) [32]byte {
	var buf [64]byte
	copy(buf[0:32], a[:])
	copy(buf[32:64], b[:])
	sum := sha256.Sum256(buf[:])
	sum[0] &= 0x1f // ensure canonical < 2^253 < R
	return sum
}

// HashPoseidonField computes circomlib-compatible Poseidon(a, b) over BN254 Fr.
func HashPoseidonField(a, b [32]byte) [32]byte {
	out, ok := poseidon.Hash2Bytes(a, b)
	if !ok {
		panic("imt: non-canonical BN254 Fr element in Poseidon hash")
	}
	return out
}

// Tree is an incremental Merkle tree with O(depth) state and rolling root history.
type Tree struct {
	mode           HashMode
	depth          int
	maxLeaves      uint32
	nextIndex      uint32
	filledSubtrees [][32]byte
	zeros          [][32]byte
	roots          [][32]byte
	currentRootIdx int
}

// NewSHA256 creates a gas-optimized IMT using native crypto/sha256 (253-bit Fr).
func NewSHA256(depth int, rootHistorySize int) *Tree {
	return newTree(HashSHA256, depth, rootHistorySize)
}

// NewPoseidon creates a circomlib-compatible Poseidon(2) IMT.
func NewPoseidon(depth int, rootHistorySize int) *Tree {
	return newTree(HashPoseidon, depth, rootHistorySize)
}

// New is an alias for NewSHA256 (recommended default for Onyx/mainnet).
func New(depth int, rootHistorySize int) *Tree {
	return NewSHA256(depth, rootHistorySize)
}

func newTree(mode HashMode, depth int, rootHistorySize int) *Tree {
	if depth < 1 || depth > MaxDepth {
		panic("imt: depth must be between 1 and 30")
	}
	if rootHistorySize <= 0 {
		rootHistorySize = DefaultRootHistorySize
	}

	zeros := make([][32]byte, depth+1)
	filled := make([][32]byte, depth)

	var cur [32]byte // zeros[0] = 0
	zeros[0] = cur
	filled[0] = cur
	for i := 1; i <= depth; i++ {
		cur = compress(mode, cur, cur)
		zeros[i] = cur
		if i < depth {
			filled[i] = cur
		}
	}

	roots := make([][32]byte, rootHistorySize)
	roots[0] = zeros[depth]

	return &Tree{
		mode:           mode,
		depth:          depth,
		maxLeaves:      uint32(1) << uint(depth),
		nextIndex:      0,
		filledSubtrees: filled,
		zeros:          zeros,
		roots:          roots,
		currentRootIdx: 0,
	}
}

func compress(mode HashMode, left, right [32]byte) [32]byte {
	if mode == HashPoseidon {
		return HashPoseidonField(left, right)
	}
	return HashSHA256Field(left, right)
}

// Insert appends a canonical BN254 Fr leaf (< R) and returns (leafIndex, newRoot).
func (t *Tree) Insert(leaf [32]byte) (uint32, [32]byte) {
	if t.nextIndex >= t.maxLeaves {
		panic("imt: tree is full")
	}
	if !field.IsCanonicalBytes(leaf[:]) {
		panic("imt: leaf is not a canonical BN254 Fr element")
	}

	idx := t.nextIndex
	curIdx := idx
	cur := leaf

	for level := 0; level < t.depth; level++ {
		var left, right [32]byte
		if curIdx&1 == 0 {
			t.filledSubtrees[level] = cur
			left = cur
			right = t.zeros[level]
		} else {
			left = t.filledSubtrees[level]
			right = cur
		}
		cur = compress(t.mode, left, right)
		curIdx >>= 1
	}

	t.currentRootIdx = (t.currentRootIdx + 1) % len(t.roots)
	t.roots[t.currentRootIdx] = cur
	t.nextIndex++
	return idx, cur
}

// Root returns the latest Merkle root.
func (t *Tree) Root() [32]byte {
	return t.roots[t.currentRootIdx]
}

// IsKnownRoot reports whether root exists in the rolling root history.
func (t *Tree) IsKnownRoot(root [32]byte) bool {
	var zero [32]byte
	if root == zero {
		return false
	}
	n := len(t.roots)
	i := t.currentRootIdx
	for step := 0; step < n; step++ {
		if t.roots[i] == root {
			return true
		}
		if i == 0 {
			i = n - 1
		} else {
			i--
		}
	}
	return false
}

// Size returns the number of inserted leaves.
func (t *Tree) Size() uint32 {
	return t.nextIndex
}

// Depth returns the tree depth.
func (t *Tree) Depth() int {
	return t.depth
}

// Mode returns the configured hash mode.
func (t *Tree) Mode() HashMode {
	return t.mode
}

// ZeroHash returns the precomputed zero hash at the given level (0..depth).
func (t *Tree) ZeroHash(level int) [32]byte {
	return t.zeros[level]
}
