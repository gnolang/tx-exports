package settle

// SplitEqual divides total into n parts that differ by at most 1 and sum to
// total. The first total%n parts get the extra unit. total must be >= 0 and
// n > 0.
func SplitEqual(total int64, n int) ([]int64, error) {
	if n <= 0 {
		return nil, ErrNoParts
	}
	if total < 0 {
		return nil, ErrNegative
	}
	base := total / int64(n)
	rem := total % int64(n)
	parts := make([]int64, n)
	for i := range parts {
		parts[i] = base
		if int64(i) < rem {
			parts[i]++
		}
	}
	return parts, nil
}

// MaxWeight bounds one weight so that total*weight fits in an int64 for any
// total up to MaxWeightedTotal (about 9.2e15, above 1e9 GNOT in ugnot).
const MaxWeight = 1000

// MaxWeightedTotal is the largest total SplitWeighted accepts.
const MaxWeightedTotal = maxInt64 / MaxWeight

// SplitWeighted divides total in proportion to weights using the largest
// remainder method: part i first gets floor(total*w[i]/sum(w)), and the units
// left over go one each to the largest remainders, ties to the earlier part.
// The parts sum to total.
//
//	SplitWeighted(100, []int64{2, 1, 1}) == [50 25 25]
//	SplitWeighted(10, []int64{1, 1, 1})  == [4 3 3]
//	SplitWeighted(7, []int64{3, 1})      == [5 2]   (5.25 -> 5, 1.75 -> 2)
//
// Weights must be in 1..MaxWeight (ErrBadWeight below 1, ErrWeightTooLarge
// above MaxWeight) and total in 0..MaxWeightedTotal.
func SplitWeighted(total int64, weights []int64) ([]int64, error) {
	if len(weights) == 0 {
		return nil, ErrNoParts
	}
	if total < 0 {
		return nil, ErrNegative
	}
	if total > MaxWeightedTotal {
		return nil, ErrOverflow
	}
	var w int64
	for _, x := range weights {
		if x <= 0 {
			return nil, ErrBadWeight
		}
		if x > MaxWeight {
			return nil, ErrWeightTooLarge
		}
		w += x
	}
	return apportion(total, weights, w), nil
}

// apportion splits total by weights summing to w (largest remainder). The
// caller guarantees total*weight fits in an int64.
func apportion(total int64, weights []int64, w int64) []int64 {
	parts := make([]int64, len(weights))
	rems := make([]int64, len(weights))
	var given int64
	for i, x := range weights {
		q := total * x
		parts[i] = q / w
		rems[i] = q % w
		given += parts[i]
	}
	left := total - given // < len(weights)
	for ; left > 0; left-- {
		bi := -1
		for i, r := range rems {
			if r >= 0 && (bi < 0 || r > rems[bi]) {
				bi = i
			}
		}
		parts[bi]++
		rems[bi] = -1 // each part gets at most one extra unit
	}
	return parts
}
