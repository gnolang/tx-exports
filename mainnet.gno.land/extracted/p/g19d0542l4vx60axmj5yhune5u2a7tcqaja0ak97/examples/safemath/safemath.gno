// Package safemath is example code for Gage: checked int64 arithmetic.
package safemath

import "errors"

var ErrOverflow = errors.New("int64 overflow")

const (
	maxInt64 = int64(^uint64(0) >> 1)
	minInt64 = -maxInt64 - 1
)

// Add returns a+b, or ErrOverflow if the sum does not fit in int64.
func Add(a, b int64) (int64, error) {
	if b > 0 && a > maxInt64-b {
		return 0, ErrOverflow
	}
	if b < 0 && a < minInt64-b {
		return 0, ErrOverflow
	}
	return a + b, nil
}
