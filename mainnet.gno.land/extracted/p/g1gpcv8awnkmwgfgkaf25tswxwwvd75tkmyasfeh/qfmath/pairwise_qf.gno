package qfmath

// computePairwiseScores applies coordination penalties across all projects
// funded by the same pair of contributors:
// P_{i,j} = sum_{p'} sqrt(c_{i,p'}) * sqrt(c_{j,p'})
// k_{i,j} = floor((M * Scale) / (M + P_{i,j}))
// Score(p) = sum_{i != j} floor((k_{i,j} * sqrt(c_{i,p}) * sqrt(c_{j,p})) / Scale).
func computePairwiseScores(buckets []*projectBucket, pairwiseM uint64) ([]uint64, error) {
	donorIDs := make(map[string]int)
	var donorCount int
	for _, b := range buckets {
		for _, d := range b.donors {
			if _, ok := donorIDs[d.contributor]; !ok {
				donorIDs[d.contributor] = donorCount
				donorCount++
			}
		}
	}

	scores := make([]uint64, len(buckets))
	if donorCount < 2 {
		return scores, nil
	}

	// Accumulate pairwise root-product overlap across all projects.
	overlap := make([]uint64, donorCount*donorCount)
	for _, b := range buckets {
		if len(b.donors) < 2 {
			continue
		}
		for i := 0; i < len(b.donors); i++ {
			idA := donorIDs[b.donors[i].contributor]
			for j := i + 1; j < len(b.donors); j++ {
				idB := donorIDs[b.donors[j].contributor]
				u, v := idA, idB
				if u > v {
					u, v = v, u
				}
				overlap[u*donorCount+v] += b.donors[i].root * b.donors[j].root
			}
		}
	}

	// Score each project using pre-computed pairwise penalty k_{i,j}.
	for pIdx, b := range buckets {
		if len(b.donors) < 2 {
			scores[pIdx] = 0
			continue
		}
		var projectScore uint64
		for i := 0; i < len(b.donors); i++ {
			idA := donorIDs[b.donors[i].contributor]
			for j := i + 1; j < len(b.donors); j++ {
				idB := donorIDs[b.donors[j].contributor]
				u, v := idA, idB
				if u > v {
					u, v = v, u
				}
				pOverlap := overlap[u*donorCount+v]
				kScaled, err := MulDiv(pairwiseM, Scale, pairwiseM+pOverlap)
				if err != nil {
					return nil, err
				}
				pairRoot := b.donors[i].root * b.donors[j].root
				weighted, err := MulDiv(kScaled, pairRoot, Scale)
				if err != nil {
					return nil, err
				}
				projectScore += weighted * 2
			}
		}
		scores[pIdx] = projectScore
	}

	return scores, nil
}
