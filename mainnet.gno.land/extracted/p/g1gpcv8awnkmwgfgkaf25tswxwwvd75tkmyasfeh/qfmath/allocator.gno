package qfmath

// ComputeAllocation deterministically distributes cfg.MatchingPool across projectIDs.
// It returns per-project results plus any conservative integer remainder.
func ComputeAllocation(
	cfg Config,
	projectIDs []uint64,
	inputs []ContributionInput,
) ([]ProjectResult, int64, error) {
	if err := validateConfig(cfg); err != nil {
		return nil, 0, err
	}

	results := make([]ProjectResult, len(projectIDs))
	if len(projectIDs) == 0 {
		return results, cfg.MatchingPool, nil
	}

	buckets, _, err := aggregateContributions(cfg, projectIDs, inputs)
	if err != nil {
		return nil, 0, err
	}

	var scores []uint64
	if cfg.Mode == ModeStandardQF {
		scores, err = computeStandardScores(buckets)
	} else {
		scores, err = computePairwiseScores(buckets, uint64(cfg.PairwiseM))
	}
	if err != nil {
		return nil, 0, err
	}

	matched, remainder, err := distributePool(uint64(cfg.MatchingPool), scores, cfg.MaxCapBPS)
	if err != nil {
		return nil, 0, err
	}

	for i, b := range buckets {
		results[i] = ProjectResult{
			ProjectID:          b.projectID,
			DirectTotal:        b.direct,
			EffectiveTotal:     b.effective,
			UniqueContributors: len(b.donors),
			Score:              scores[i],
			MatchedAmount:      int64(matched[i]),
		}
	}
	return results, int64(remainder), nil
}

func validateConfig(cfg Config) error {
	if cfg.MatchingPool < 0 || cfg.ConvictionMaxBPS < 0 {
		return ErrInvalidConfig
	}
	if cfg.MaxCapBPS < 0 || cfg.MaxCapBPS > int64(BpsDenominator) {
		return ErrInvalidConfig
	}
	if cfg.Mode != ModeStandardQF && cfg.Mode != ModePairwiseQF {
		return ErrInvalidConfig
	}
	if cfg.Mode == ModePairwiseQF && cfg.PairwiseM <= 0 {
		return ErrInvalidConfig
	}
	return nil
}

func distributePool(pool uint64, scores []uint64, maxCapBPS int64) ([]uint64, uint64, error) {
	matched := make([]uint64, len(scores))
	if pool == 0 {
		return matched, 0, nil
	}

	var totalScore uint64
	for _, s := range scores {
		totalScore += s
	}
	if totalScore == 0 {
		return matched, pool, nil
	}

	capAmt := pool
	if maxCapBPS > 0 {
		var err error
		capAmt, err = MulDiv(pool, uint64(maxCapBPS), BpsDenominator)
		if err != nil {
			return nil, 0, err
		}
	}

	capped := make([]bool, len(scores))
	remainingPool := pool

	for iter := 0; iter < 3 && remainingPool > 0; iter++ {
		var activeScore uint64
		for i, s := range scores {
			if !capped[i] {
				activeScore += s
			}
		}
		if activeScore == 0 {
			break
		}

		var allocatedThisPass uint64
		var hitCap bool
		for i, s := range scores {
			if capped[i] || s == 0 {
				continue
			}
			share, err := MulDiv(remainingPool, s, activeScore)
			if err != nil {
				return nil, 0, err
			}
			if matched[i]+share >= capAmt {
				delta := capAmt - matched[i]
				matched[i] = capAmt
				capped[i] = true
				allocatedThisPass += delta
				hitCap = true
			} else {
				matched[i] += share
				allocatedThisPass += share
			}
		}
		remainingPool -= allocatedThisPass
		if !hitCap {
			break
		}
	}

	var sumMatched uint64
	for _, m := range matched {
		sumMatched += m
	}
	return matched, pool - sumMatched, nil
}
