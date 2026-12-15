package tickprice

import "errors"

var (
	ErrTickRange  = errors.New("tickprice: tick out of range")
	ErrZeroWindow = errors.New("tickprice: zero averaging window")
)
