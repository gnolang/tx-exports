package tabtally

// Split divides amount between len(weights) parts proportionally to the
// weights, using the largest-remainder method so the parts always add up to
// amount exactly. Ties go to the earlier part, so the result is deterministic.
func Split(amount int64, weights []int64) ([]int64, error) {
	if amount <= 0 {
		return nil, ErrBadAmount
	}
	if len(weights) == 0 {
		return nil, ErrNoParticipants
	}
	var total int64
	for _, w := range weights {
		if w <= 0 {
			return nil, ErrBadWeights
		}
		total += w
		if total > 1<<31 || amount > 1<<31 {
			// keep amount*weight safely inside int64
			return nil, ErrBadWeights
		}
	}
	parts := make([]int64, len(weights))
	rems := make([]int64, len(weights))
	var assigned int64
	for i, w := range weights {
		parts[i] = amount * w / total
		rems[i] = amount * w % total
		assigned += parts[i]
	}
	left := amount - assigned // 0 <= left < len(weights)
	for left > 0 {
		best := 0
		for i := 1; i < len(rems); i++ {
			if rems[i] > rems[best] {
				best = i
			}
		}
		parts[best]++
		rems[best] = -1
		left--
	}
	return parts, nil
}
