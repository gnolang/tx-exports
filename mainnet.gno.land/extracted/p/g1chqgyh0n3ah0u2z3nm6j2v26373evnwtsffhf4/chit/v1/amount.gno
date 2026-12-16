package chit

import "errors"

var (
	ErrNegativeAmount  = errors.New("chit: negative amount")
	ErrNegativeSettled = errors.New("chit: negative settled total")
	ErrNotIncreasing   = errors.New("chit: receipt total is not above the settled total")
	ErrAboveCapacity   = errors.New("chit: receipt total is above the channel capacity")
)

// Payable returns how much a receipt for cumulative adds on a channel that has
// already paid out settled and holds capacity in total. It rejects a receipt
// that does not move the total forward or that exceeds the channel.
func Payable(cumulative, settled, capacity int64) (int64, error) {
	if cumulative < 0 || capacity < 0 {
		return 0, ErrNegativeAmount
	}
	if settled < 0 {
		return 0, ErrNegativeSettled
	}
	if cumulative > capacity {
		return 0, ErrAboveCapacity
	}
	if cumulative <= settled {
		return 0, ErrNotIncreasing
	}
	return cumulative - settled, nil
}
