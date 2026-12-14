package keel

import "errors"

type RangeOrderStatus string

const (
	OrderOpen      RangeOrderStatus = "open"
	OrderFilled    RangeOrderStatus = "filled"
	OrderCancelled RangeOrderStatus = "cancelled"
)

// RangeOrder models a single-sided CLMM limit/range order backed by one LP NFT.
type RangeOrder struct {
	ID         uint64
	Owner      string
	ZeroForOne bool
	PositionID uint64
	Lower      int32
	Upper      int32
	AmountIn   int64
	Liquidity  U256
	Status     RangeOrderStatus
	Out0       int64
	Out1       int64
}

// ValidateRangeOrder checks that the order is strictly single-sided outside spot
// on a spacing-aligned tick band with positive input.
func ValidateRangeOrder(spot, lower, upper, spacing int32, zeroForOne bool, amount int64) error {
	if amount <= 0 || !validBand(lower, upper, spacing) {
		return errRange
	}
	if zeroForOne {
		if lower <= spot {
			return errors.New("zeroForOne range order must sit strictly above spot")
		}
		return nil
	}
	if upper > spot {
		return errors.New("!zeroForOne range order must sit at or below spot")
	}
	return nil
}

// IsRangeOrderFillable reports true once price has crossed all the way through
// the order's target range so the single-sided position has converted 100%.
func IsRangeOrderFillable(o *RangeOrder, spot int32) bool {
	if o == nil || o.Status != OrderOpen || o.PositionID == 0 || o.Liquidity.IsZero() {
		return false
	}
	if o.ZeroForOne {
		return spot >= o.Upper
	}
	return spot < o.Lower
}

// SplitOrderFee splits harvested swap fees (7% treasury, 3% keeper, 90% owner)
// while leaving 100% of principal untouched.
func SplitOrderFee(fee0, fee1 int64) (treasury0, treasury1, keeper0, keeper1, ownerFee0, ownerFee1 int64) {
	if fee0 < 0 || fee1 < 0 {
		panic("negative order fee")
	}
	treasury0 = proRata(fee0, 7, 100)
	treasury1 = proRata(fee1, 7, 100)
	keeper0 = proRata(fee0, 3, 100)
	keeper1 = proRata(fee1, 3, 100)
	ownerFee0 = fee0 - treasury0 - keeper0
	ownerFee1 = fee1 - treasury1 - keeper1
	return
}
