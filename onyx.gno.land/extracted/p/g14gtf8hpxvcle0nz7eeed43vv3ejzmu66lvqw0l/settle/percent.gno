package settle

import "errors"

// ErrBadPercent means a SplitPercent value is outside 0..10000 or the values
// do not sum to 10000.
var ErrBadPercent = errors.New("settle: basis points must sum to 10000")

// MaxPercentTotal is the largest total SplitPercent accepts, so that
// total*10000 fits in an int64.
const MaxPercentTotal = maxInt64 / 10000

// SplitPercent divides total by percentages given in basis points (1/100 of
// a percent, so 2550 = 25.5%). Each value must be in 0..10000 and they must
// sum to exactly 10000. The parts sum exactly to total: everyone gets
// floor(total*bp/10000), and leftover units go one each to the largest
// remainders, ties to the earlier part. A 0 bp part always gets 0.
//
//	SplitPercent(100, []int64{3334, 3333, 3333}) == [34 33 33]
//	SplitPercent(1, []int64{5000, 5000})         == [1 0]
func SplitPercent(total int64, basisPoints []int64) ([]int64, error) {
	if len(basisPoints) == 0 {
		return nil, ErrNoParts
	}
	if total < 0 {
		return nil, ErrNegative
	}
	if total > MaxPercentTotal {
		return nil, ErrOverflow
	}
	var sum int64
	for _, bp := range basisPoints {
		if bp < 0 || bp > 10000 {
			return nil, ErrBadPercent
		}
		sum += bp
	}
	if sum != 10000 {
		return nil, ErrBadPercent
	}
	return apportion(total, basisPoints, 10000), nil
}
