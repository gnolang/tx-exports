package receipt

import (
	"crypto/sha256"
	"errors"
)

// Accumulator is an append-only Merkle tree over leaf hashes, hashed as RFC 6962 (RFC 9162 section 2.1). It keeps every
// leaf, so anyone can rebuild a proof for any past size, and the roots of its complete subtrees, so a new root costs
// O(log n) hashes. The zero value is an empty tree.
type Accumulator struct {
	leaves   [][32]byte
	frontier []subtree
}

type subtree struct {
	hash [32]byte
	size uint64
}

// Size is the number of leaves.
func (a *Accumulator) Size() uint64 {
	return uint64(len(a.leaves))
}

// Append adds a leaf hash and returns its index, from 0.
func (a *Accumulator) Append(leaf [32]byte) uint64 {
	index := uint64(len(a.leaves))
	a.leaves = append(a.leaves, leaf)
	a.frontier = append(a.frontier, subtree{hash: leaf, size: 1})
	for len(a.frontier) >= 2 {
		n := len(a.frontier)
		left, right := a.frontier[n-2], a.frontier[n-1]
		if left.size != right.size {
			break
		}
		a.frontier = append(a.frontier[:n-2], subtree{hash: NodeHash(left.hash, right.hash), size: left.size * 2})
	}
	return index
}

// Root is the tree head over every leaf so far (MTH of RFC 6962). The empty tree's root is SHA-256 of nothing.
func (a *Accumulator) Root() [32]byte {
	n := len(a.frontier)
	if n == 0 {
		return sha256.Sum256(nil)
	}
	root := a.frontier[n-1].hash
	for i := n - 2; i >= 0; i-- {
		root = NodeHash(a.frontier[i].hash, root)
	}
	return root
}

// Leaf returns the leaf hash at index.
func (a *Accumulator) Leaf(index uint64) ([32]byte, bool) {
	if index >= uint64(len(a.leaves)) {
		return [32]byte{}, false
	}
	return a.leaves[index], true
}

var errProofRange = errors.New("the index must be below the size, and the size at most the number of leaves")

// RootAt is the tree head over the first size leaves, the root as it was when the tree had that many.
func (a *Accumulator) RootAt(size uint64) ([32]byte, error) {
	if size > uint64(len(a.leaves)) {
		return [32]byte{}, errProofRange
	}
	return mth(a.leaves[:size]), nil
}

// Proof is the audit path of the leaf at index in the tree of the first size leaves (PATH of RFC 6962 section
// 2.1.1), from the leaf's sibling up to the root's children.
func (a *Accumulator) Proof(index, size uint64) ([][32]byte, error) {
	if index >= size || size > uint64(len(a.leaves)) {
		return nil, errProofRange
	}
	return path(int(index), a.leaves[:size]), nil
}

// VerifyInclusion checks an audit path against a root (RFC 9162 section 2.1.3.2): true only if leaf is the leaf at
// index of the tree of size leaves whose head is root.
func VerifyInclusion(index, size uint64, leaf [32]byte, proof [][32]byte, root [32]byte) bool {
	if index >= size {
		return false
	}
	fn, sn := index, size-1
	r := leaf
	for _, p := range proof {
		if sn == 0 {
			return false
		}
		if fn&1 == 1 || fn == sn {
			r = NodeHash(p, r)
			if fn&1 == 0 {
				for fn&1 == 0 && fn != 0 {
					fn >>= 1
					sn >>= 1
				}
			}
		} else {
			r = NodeHash(r, p)
		}
		fn >>= 1
		sn >>= 1
	}
	return sn == 0 && r == root
}

// mth is MTH(D[n]) of RFC 6962 section 2.1, by its definition (used for past sizes and in tests; Root is the fast way).
func mth(leaves [][32]byte) [32]byte {
	n := len(leaves)
	if n == 0 {
		return sha256.Sum256(nil)
	}
	if n == 1 {
		return leaves[0]
	}
	k := splitPoint(n)
	return NodeHash(mth(leaves[:k]), mth(leaves[k:]))
}

// path is PATH(m, D[n]) of RFC 6962 section 2.1.1.
func path(m int, leaves [][32]byte) [][32]byte {
	n := len(leaves)
	if n <= 1 {
		return nil
	}
	k := splitPoint(n)
	if m < k {
		return append(path(m, leaves[:k]), mth(leaves[k:]))
	}
	return append(path(m-k, leaves[k:]), mth(leaves[:k]))
}

// splitPoint is the largest power of two smaller than n (n > 1).
func splitPoint(n int) int {
	k := 1
	for k*2 < n {
		k *= 2
	}
	return k
}
