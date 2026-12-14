// Package avl implements a deterministic, zero-dependency, self-balancing O(log N)
// AVL Tree for Gno.land realms, providing sorted iteration, prefix range queries,
// O(log N) point lookups/deletions, and bounded storage reclamation on Remove.
package avl

import "strconv"

// Node is a single balanced binary search tree node.
type Node struct {
	key    string
	value  any
	height int8
	size   int
	left   *Node
	right  *Node
}

// Tree is a self-balancing AVL tree mapping string keys to arbitrary values.
type Tree struct {
	root *Node
}

// NewTree constructs an empty AVL tree.
func NewTree() *Tree {
	return &Tree{}
}

// PadUint64 formats a uint64 as a fixed 20-digit zero-padded string so lexicographic
// AVL ordering matches exact ascending numeric order.
func PadUint64(n uint64) string {
	s := strconv.FormatUint(n, 10)
	if len(s) >= 20 {
		return s
	}
	const zeros = "00000000000000000000"
	return zeros[:20-len(s)] + s
}

// Size returns the number of entries stored in the tree in O(1).
func (t *Tree) Size() int {
	if t == nil || t.root == nil {
		return 0
	}
	return t.root.size
}

// Height returns the balanced height of the tree.
func (t *Tree) Height() int8 {
	if t == nil || t.root == nil {
		return 0
	}
	return t.root.height
}

// Has reports whether key exists in O(log N).
func (t *Tree) Has(key string) bool {
	_, ok := t.Get(key)
	return ok
}

// Get retrieves the value for key in O(log N).
func (t *Tree) Get(key string) (any, bool) {
	if t == nil {
		return nil, false
	}
	n := t.root
	for n != nil {
		if key < n.key {
			n = n.left
		} else if key > n.key {
			n = n.right
		} else {
			return n.value, true
		}
	}
	return nil, false
}

// Set inserts or updates key -> value in O(log N), rebalancing via AVL rotations.
// Returns true if an existing key was updated, false if a new key was inserted.
func (t *Tree) Set(key string, value any) bool {
	var updated bool
	t.root, updated = insertNode(t.root, key, value)
	return updated
}

// Remove deletes key from the tree in O(log N), rebalancing and freeing the node
// for Gno storage-deposit reclamation. Returns (oldValue, removed).
func (t *Tree) Remove(key string) (any, bool) {
	if t == nil || t.root == nil {
		return nil, false
	}
	var old any
	var removed bool
	t.root, old, removed = removeNode(t.root, key)
	return old, removed
}

// Iterate visits keys in ascending lexicographic order within [start, end)
// (empty start/end means unbounded). Returning true from cb stops iteration early.
func (t *Tree) Iterate(start, end string, cb func(key string, value any) bool) bool {
	if t == nil || t.root == nil {
		return false
	}
	return iterateNode(t.root, start, end, true, cb)
}

// ReverseIterate visits keys in descending lexicographic order within [start, end).
// Returning true from cb stops iteration early.
func (t *Tree) ReverseIterate(start, end string, cb func(key string, value any) bool) bool {
	if t == nil || t.root == nil {
		return false
	}
	return iterateNode(t.root, start, end, false, cb)
}

func nodeHeight(n *Node) int8 {
	if n == nil {
		return 0
	}
	return n.height
}

func nodeSize(n *Node) int {
	if n == nil {
		return 0
	}
	return n.size
}

func updateMeta(n *Node) {
	lh := nodeHeight(n.left)
	rh := nodeHeight(n.right)
	if lh > rh {
		n.height = lh + 1
	} else {
		n.height = rh + 1
	}
	n.size = nodeSize(n.left) + nodeSize(n.right) + 1
}

func balanceFactor(n *Node) int8 {
	if n == nil {
		return 0
	}
	return nodeHeight(n.left) - nodeHeight(n.right)
}

func rotateRight(y *Node) *Node {
	x := y.left
	t2 := x.right
	x.right = y
	y.left = t2
	updateMeta(y)
	updateMeta(x)
	return x
}

func rotateLeft(x *Node) *Node {
	y := x.right
	t2 := y.left
	y.left = x
	x.right = t2
	updateMeta(x)
	updateMeta(y)
	return y
}

func rebalance(n *Node) *Node {
	updateMeta(n)
	bf := balanceFactor(n)
	if bf > 1 {
		if balanceFactor(n.left) < 0 {
			n.left = rotateLeft(n.left)
		}
		return rotateRight(n)
	}
	if bf < -1 {
		if balanceFactor(n.right) > 0 {
			n.right = rotateRight(n.right)
		}
		return rotateLeft(n)
	}
	return n
}

func insertNode(n *Node, key string, value any) (*Node, bool) {
	if n == nil {
		return &Node{key: key, value: value, height: 1, size: 1}, false
	}
	var updated bool
	if key < n.key {
		n.left, updated = insertNode(n.left, key, value)
	} else if key > n.key {
		n.right, updated = insertNode(n.right, key, value)
	} else {
		n.value = value
		return n, true
	}
	return rebalance(n), updated
}

func minNode(n *Node) *Node {
	for n.left != nil {
		n = n.left
	}
	return n
}

func removeNode(n *Node, key string) (*Node, any, bool) {
	if n == nil {
		return nil, nil, false
	}
	var old any
	var removed bool
	if key < n.key {
		n.left, old, removed = removeNode(n.left, key)
	} else if key > n.key {
		n.right, old, removed = removeNode(n.right, key)
	} else {
		old = n.value
		removed = true
		if n.left == nil {
			return n.right, old, true
		}
		if n.right == nil {
			return n.left, old, true
		}
		succ := minNode(n.right)
		n.key = succ.key
		n.value = succ.value
		n.right, _, _ = removeNode(n.right, succ.key)
	}
	if !removed {
		return n, nil, false
	}
	return rebalance(n), old, true
}

func iterateNode(n *Node, start, end string, asc bool, cb func(string, any) bool) bool {
	if n == nil {
		return false
	}
	afterStart := start == "" || n.key >= start
	beforeEnd := end == "" || n.key < end

	if asc {
		if afterStart && n.left != nil {
			if iterateNode(n.left, start, end, true, cb) {
				return true
			}
		}
		if afterStart && beforeEnd {
			if cb(n.key, n.value) {
				return true
			}
		}
		if beforeEnd && n.right != nil {
			if iterateNode(n.right, start, end, true, cb) {
				return true
			}
		}
		return false
	}

	if beforeEnd && n.right != nil {
		if iterateNode(n.right, start, end, false, cb) {
			return true
		}
	}
	if afterStart && beforeEnd {
		if cb(n.key, n.value) {
			return true
		}
	}
	if afterStart && n.left != nil {
		if iterateNode(n.left, start, end, false, cb) {
			return true
		}
	}
	return false
}
