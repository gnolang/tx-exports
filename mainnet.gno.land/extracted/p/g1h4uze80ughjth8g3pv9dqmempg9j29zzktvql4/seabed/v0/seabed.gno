package seabed

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
)

const (
	Size   = 10
	Cells  = Size * Size
	Depth  = 7
	Leaves = 1 << Depth
)

type Hash [32]byte

var (
	ErrBadIndex = errors.New("seabed: cell index out of board")
	ErrBadCell  = errors.New("seabed: cell value must be 0 or 1")
	ErrBadProof = errors.New("seabed: proof must hold 7 hashes")
	ErrBadHex   = errors.New("seabed: malformed hex")
)

func LeafHash(index int, cell int, salt Hash) Hash {
	buf := make([]byte, 0, 34)
	buf = append(buf, byte(index), byte(cell))
	buf = append(buf, salt[:]...)
	return Hash(sha256.Sum256(buf))
}

func NodeHash(left, right Hash) Hash {
	buf := make([]byte, 0, 64)
	buf = append(buf, left[:]...)
	buf = append(buf, right[:]...)
	return Hash(sha256.Sum256(buf))
}

func RootFromProof(index int, cell int, salt Hash, proof []Hash) (Hash, error) {
	if index < 0 || index >= Cells {
		return Hash{}, ErrBadIndex
	}
	if cell != 0 && cell != 1 {
		return Hash{}, ErrBadCell
	}
	if len(proof) != Depth {
		return Hash{}, ErrBadProof
	}
	acc := LeafHash(index, cell, salt)
	pos := index
	for _, sibling := range proof {
		if pos%2 == 0 {
			acc = NodeHash(acc, sibling)
		} else {
			acc = NodeHash(sibling, acc)
		}
		pos >>= 1
	}
	return acc, nil
}

func Verify(root Hash, index int, cell int, salt Hash, proof []Hash) bool {
	got, err := RootFromProof(index, cell, salt, proof)
	return err == nil && got == root
}

func BoardRoot(cells []int, salts []Hash) Hash {
	level := make([]Hash, Leaves)
	for i := 0; i < Cells; i++ {
		level[i] = LeafHash(i, cells[i], salts[i])
	}
	for len(level) > 1 {
		next := make([]Hash, len(level)/2)
		for i := range next {
			next[i] = NodeHash(level[2*i], level[2*i+1])
		}
		level = next
	}
	return level[0]
}

func Proof(cells []int, salts []Hash, index int) []Hash {
	level := make([]Hash, Leaves)
	for i := 0; i < Cells; i++ {
		level[i] = LeafHash(i, cells[i], salts[i])
	}
	out := make([]Hash, 0, Depth)
	pos := index
	for len(level) > 1 {
		out = append(out, level[pos^1])
		next := make([]Hash, len(level)/2)
		for i := range next {
			next[i] = NodeHash(level[2*i], level[2*i+1])
		}
		level = next
		pos >>= 1
	}
	return out
}

func ParseHash(s string) (Hash, error) {
	b, err := hex.DecodeString(s)
	if err != nil || len(b) != 32 {
		return Hash{}, ErrBadHex
	}
	var h Hash
	copy(h[:], b)
	return h, nil
}

func ParseProof(s string) ([]Hash, error) {
	if len(s) != Depth*64 {
		return nil, ErrBadProof
	}
	out := make([]Hash, Depth)
	for i := range out {
		h, err := ParseHash(s[i*64 : (i+1)*64])
		if err != nil {
			return nil, err
		}
		out[i] = h
	}
	return out, nil
}

func (h Hash) String() string {
	return hex.EncodeToString(h[:])
}
