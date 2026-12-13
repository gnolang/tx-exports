// Package leanimt is the Lean Incremental Merkle Tree of zk-kit with the Poseidon hash: the tree a
// Semaphore group is. A node with no right sibling is carried up unhashed, so the depth grows only
// as needed (ceil(log2(size))) and an insertion hashes at most depth times.
//
// Nodes and the leaf index live in AVL trees, so an insertion writes O(log size) objects however
// large the group grows.
package leanimt

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/hush/poseidon/v1"
)

// Tree is an append-only LeanIMT. The zero value is an empty tree.
type Tree struct {
	size  int
	depth int
	nodes avl.Tree // key(level, index) -> []byte; level 0 holds the leaves
	index avl.Tree // leaf bytes -> int
}

func key(level, index int) string {
	l, i := strconv.Itoa(level), strconv.Itoa(index)
	return "00"[len(l):] + l + ":" + "0000000000"[len(i):] + i
}

func (t *Tree) node(level, index int) []byte {
	return t.nodes.Get(key(level, index)).([]byte)
}

// Size is the number of leaves.
func (t *Tree) Size() int { return t.size }

// Depth is the number of levels above the leaves: ceil(log2(Size)), 0 for one leaf or none.
func (t *Tree) Depth() int { return t.depth }

// Root returns the root, or nil for an empty tree. A tree of one leaf has that leaf as its root.
func (t *Tree) Root() []byte {
	if t.size == 0 {
		return nil
	}
	return t.node(t.depth, 0)
}

// Leaf returns leaf i.
func (t *Tree) Leaf(i int) []byte {
	if i < 0 || i >= t.size {
		panic("leanimt: no such leaf")
	}
	return t.node(0, i)
}

// IndexOf returns the index of leaf, or -1.
func (t *Tree) IndexOf(leaf []byte) int {
	v := t.index.Get(string(leaf))
	if v == nil {
		return -1
	}
	return v.(int)
}

// Insert appends a leaf and returns its index. It panics on a leaf that is zero, not a field
// element, or already in the tree.
func (t *Tree) Insert(leaf []byte) int {
	if !poseidon.IsField(leaf) || isZero(leaf) {
		panic("leanimt: leaf must be a non-zero field element")
	}
	if t.IndexOf(leaf) >= 0 {
		panic("leanimt: leaf already in the tree")
	}
	leaf = append([]byte{}, leaf...)
	index := t.size
	t.nodes.Set(key(0, index), leaf)
	t.index.Set(string(leaf), index)
	t.size++
	for (1 << t.depth) < t.size {
		t.depth++
	}
	node := leaf
	for level := 0; level < t.depth; level++ {
		if index&1 == 1 {
			node = poseidon.Hash2(t.node(level, index-1), node)
		}
		index >>= 1
		t.nodes.Set(key(level+1, index), node)
	}
	return t.size - 1
}

func isZero(b []byte) bool {
	for _, c := range b {
		if c != 0 {
			return false
		}
	}
	return true
}
