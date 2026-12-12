package qfmath

// computeStandardScores evaluates classic quadratic matching:
// Score(p) = sum_{i != j} sqrt(c_{i,p}) * sqrt(c_{j,p}).
func computeStandardScores(buckets []*projectBucket) ([]uint64, error) {
	scores := make([]uint64, len(buckets))
	for pIdx, b := range buckets {
		if len(b.donors) < 2 {
			scores[pIdx] = 0
			continue
		}

		var score uint64
		for i := 0; i < len(b.donors); i++ {
			for j := i + 1; j < len(b.donors); j++ {
				term := b.donors[i].root * b.donors[j].root
				score += term * 2
			}
		}
		scores[pIdx] = score
	}
	return scores, nil
}
