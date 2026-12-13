package claimcheck

import "crypto/sha256"

// Leaf is checkpoint c of a claim: sha256(0x00 || c as 8 bytes, big endian ||
// sha256(state)). The index is in the leaf, so a state cannot be moved to
// another checkpoint, and the 0x00 prefix keeps a leaf from passing as a node.
func Leaf(c int, state []byte) []byte {
	if c < 0 {
		panic("claimcheck: negative checkpoint")
	}
	h := sha256.Sum256(state)
	b := make([]byte, 0, 41)
	b = append(b, 0)
	for s := 56; s >= 0; s -= 8 {
		b = append(b, byte(uint64(c)>>uint(s)))
	}
	b = append(b, h[:]...)
	l := sha256.Sum256(b)
	return l[:]
}

// hash is sha256(b).
func hash(b []byte) []byte {
	h := sha256.Sum256(b)
	return h[:]
}

// node hashes two children: sha256(0x01 || left || right).
func node(l, r []byte) []byte {
	b := make([]byte, 0, 65)
	b = append(b, 1)
	b = append(b, l...)
	b = append(b, r...)
	h := sha256.Sum256(b)
	return h[:]
}

// Root returns the Merkle root of leaves: each level pairs neighbours left to
// right, and a last node without a partner moves up unchanged. One leaf is
// its own root. It panics on no leaves.
func Root(leaves [][]byte) []byte {
	if len(leaves) == 0 {
		panic("claimcheck: no leaves")
	}
	level := leaves
	for len(level) > 1 {
		up := make([][]byte, 0, (len(level)+1)/2)
		for i := 0; i < len(level); i += 2 {
			if i+1 < len(level) {
				up = append(up, node(level[i], level[i+1]))
			} else {
				up = append(up, level[i])
			}
		}
		level = up
	}
	return level[0]
}

// Proof returns the siblings on the path from leaf c to the root, bottom
// first (a level where the node has no partner adds nothing).
func Proof(leaves [][]byte, c int) [][]byte {
	if c < 0 || c >= len(leaves) {
		panic("claimcheck: no such leaf")
	}
	var p [][]byte
	level := leaves
	for len(level) > 1 {
		if c%2 == 1 {
			p = append(p, level[c-1])
		} else if c+1 < len(level) {
			p = append(p, level[c+1])
		}
		up := make([][]byte, 0, (len(level)+1)/2)
		for i := 0; i < len(level); i += 2 {
			if i+1 < len(level) {
				up = append(up, node(level[i], level[i+1]))
			} else {
				up = append(up, level[i])
			}
		}
		level = up
		c /= 2
	}
	return p
}

// Verify reports whether leaf is leaf c of a tree of n leaves with the given
// root, by the siblings in proof (as Proof returns them, every one used).
func Verify(root, leaf []byte, c, n int, proof [][]byte) bool {
	if c < 0 || c >= n || len(leaf) != 32 {
		return false
	}
	h, k := leaf, 0
	for size := n; size > 1; size = (size + 1) / 2 {
		if c%2 == 1 {
			if k >= len(proof) {
				return false
			}
			h = node(proof[k], h)
			k++
		} else if c+1 < size {
			if k >= len(proof) {
				return false
			}
			h = node(h, proof[k])
			k++
		}
		c /= 2
	}
	return k == len(proof) && equal(h, root)
}

func equal(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
