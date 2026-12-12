package qfmath

// ComputeConvictionWeight returns the fixed-point multiplier (scaled by Scale)
// for a contribution submitted at blockHeight.
func ComputeConvictionWeight(blockHeight int64, cfg Config) uint64 {
	if cfg.ConvictionMaxBPS <= 0 || cfg.EndBlock <= cfg.StartBlock || blockHeight >= cfg.EndBlock {
		return Scale
	}

	clamped := blockHeight
	if clamped < cfg.StartBlock {
		clamped = cfg.StartBlock
	}

	duration := uint64(cfg.EndBlock - cfg.StartBlock)
	remaining := uint64(cfg.EndBlock - clamped)

	maxBonus, err := MulDiv(uint64(cfg.ConvictionMaxBPS), Scale, BpsDenominator)
	if err != nil {
		return Scale
	}
	bonus, err := MulDiv(maxBonus, remaining, duration)
	if err != nil {
		return Scale
	}
	return Scale + bonus
}

type aggregatedDonor struct {
	contributor string
	direct      int64
	effective   uint64
	root        uint64
}

type projectBucket struct {
	projectID uint64
	direct    int64
	effective int64
	donors    []aggregatedDonor
	donorIdx  map[string]int
}

func aggregateContributions(
	cfg Config,
	projectIDs []uint64,
	inputs []ContributionInput,
) ([]*projectBucket, map[uint64]*projectBucket, error) {
	buckets := make([]*projectBucket, len(projectIDs))
	byID := make(map[uint64]*projectBucket, len(projectIDs))

	for i, pid := range projectIDs {
		b := &projectBucket{
			projectID: pid,
			donorIdx:  make(map[string]int),
		}
		buckets[i] = b
		byID[pid] = b
	}

	for _, in := range inputs {
		if in.Amount < 0 {
			return nil, nil, ErrNegativeAmount
		}
		if in.Amount == 0 || in.Contributor == "" {
			continue
		}
		b, ok := byID[in.ProjectID]
		if !ok {
			continue
		}

		weight := ComputeConvictionWeight(in.BlockHeight, cfg)
		eff, err := MulDiv(uint64(in.Amount), weight, Scale)
		if err != nil {
			return nil, nil, err
		}

		idx, exists := b.donorIdx[in.Contributor]
		if !exists {
			idx = len(b.donors)
			b.donorIdx[in.Contributor] = idx
			b.donors = append(b.donors, aggregatedDonor{contributor: in.Contributor})
		}

		b.donors[idx].direct += in.Amount
		b.donors[idx].effective += eff
		b.direct += in.Amount
		b.effective += int64(eff)
	}

	for _, b := range buckets {
		for i := range b.donors {
			b.donors[i].root = ISqrt(b.donors[i].effective)
		}
	}

	return buckets, byID, nil
}
