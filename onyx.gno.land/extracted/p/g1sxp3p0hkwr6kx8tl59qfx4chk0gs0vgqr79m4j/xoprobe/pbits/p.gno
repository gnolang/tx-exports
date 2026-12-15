package pbits

import "math/bits"

func M(a uint64) uint64 {
	h, _ := bits.Mul64(a, a)
	return h
}
