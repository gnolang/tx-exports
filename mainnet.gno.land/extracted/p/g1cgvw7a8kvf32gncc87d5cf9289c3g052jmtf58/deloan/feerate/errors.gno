package feerate

import "errors"

var (
	errKink    = errors.New("feerate: kink must be strictly between 0 and 1")
	errTooHigh = errors.New("feerate: curve exceeds the maximum annual rate")
)
