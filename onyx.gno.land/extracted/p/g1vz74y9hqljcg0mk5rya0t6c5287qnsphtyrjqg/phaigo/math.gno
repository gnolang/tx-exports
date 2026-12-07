package phaigo

import "errors"

const (
	maxInt64 = int64(^uint64(0) >> 1)
	minInt64 = -maxInt64 - 1
)

var ErrNonPositive = errors.New("phaigo: amount must be positive")

// SafeAddInt64 returns a+b and false if the sum overflows.
func SafeAddInt64(a, b int64) (int64, bool) {
	if (b > 0 && a > maxInt64-b) || (b < 0 && a < minInt64-b) {
		return 0, false
	}
	return a + b, true
}

// SafeMulInt64 returns a*b and false if the product overflows.
func SafeMulInt64(a, b int64) (int64, bool) {
	if a == 0 || b == 0 {
		return 0, true
	}
	if (a == -1 && b == minInt64) || (b == -1 && a == minInt64) {
		return 0, false
	}
	c := a * b
	if c/b != a {
		return 0, false
	}
	return c, true
}

// ValidatePositiveAmount rejects zero and negative amounts.
func ValidatePositiveAmount(amount int64) error {
	if amount <= 0 {
		return ErrNonPositive
	}
	return nil
}
