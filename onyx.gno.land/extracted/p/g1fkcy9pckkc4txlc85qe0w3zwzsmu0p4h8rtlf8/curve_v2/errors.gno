package curve_v2

import "errors"

var (
	ErrBadParams     = errors.New("curve: invalid parameters")
	ErrZeroAmount    = errors.New("curve: amount must be positive")
	ErrCurveComplete = errors.New("curve: curve is complete")
	ErrExceedsSold   = errors.New("curve: cannot sell more than has been sold")
	ErrOverflow      = errors.New("curve: amount overflow")
	ErrInvariant     = errors.New("curve: internal invariant violated")
	ErrBadPool       = errors.New("curve: pool needs positive reserves and a valid fee")
)
