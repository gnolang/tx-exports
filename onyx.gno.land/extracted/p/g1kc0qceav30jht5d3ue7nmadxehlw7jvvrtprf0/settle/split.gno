package settle

import "errors"

var ErrBadWeights = errors.New("settle: weights must be positive")

// MaxWeight caps a single share weight. With amounts kept under 1e15 this
// keeps total*weight inside int64.
const MaxWeight = 1000

// Split divides total into len(weights) parts proportional to weights, in
// whole units, so that the parts always add back up to total.
//
// The units that don't divide evenly go one each to the parts with the largest
// fractional remainder, earliest index first on ties. So 100 split three ways
// is 34, 33, 33: never 33, 33, 33 with a unit lost, and never a rounding
// error the payer has to eat.
func Split(total int64, weights []int64) ([]int64, error) {
	if len(weights) == 0 {
		return nil, ErrBadWeights
	}
	if total < 0 || total > 1e15 {
		return nil, ErrOverflow
	}
	var sum int64
	for _, w := range weights {
		if w <= 0 || w > MaxWeight {
			return nil, ErrBadWeights
		}
		sum += w
	}

	parts := make([]int64, len(weights))
	rems := make([]int64, len(weights))
	var given int64
	for i, w := range weights {
		parts[i] = total * w / sum
		rems[i] = total * w % sum
		given += parts[i]
	}

	// Hand out the leftovers, at most len(weights)-1 of them.
	for left := total - given; left > 0; left-- {
		best := -1
		for i := range rems {
			if rems[i] >= 0 && (best < 0 || rems[i] > rems[best]) {
				best = i
			}
		}
		parts[best]++
		rems[best] = -1 // each part gets at most one extra unit
	}
	return parts, nil
}
