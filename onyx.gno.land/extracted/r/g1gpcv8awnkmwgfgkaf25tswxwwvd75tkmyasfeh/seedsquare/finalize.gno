package seedsquare

import (
	"chain/runtime"

	"gno.land/p/g1gpcv8awnkmwgfgkaf25tswxwwvd75tkmyasfeh/qfmath"
)

// FinalizeRound deterministically computes QF allocations after EndBlock has passed.
func FinalizeRound(cur realm, roundID uint64) {
	r := mustGetRound(roundID)
	if r.Status != StatusOpen {
		panic("round already finalized or cancelled")
	}
	if runtime.ChainHeight() <= r.EndBlock {
		panic("round has not ended yet")
	}

	approvedIDs, results, remainder, err := previewRoundAllocation(r)
	if err != nil {
		panic(err.Error())
	}

	for i, pid := range approvedIDs {
		p := mustGetProject(pid)
		p.DirectTotal = results[i].DirectTotal
		p.EffectiveTotal = results[i].EffectiveTotal
		p.UniqueDonors = results[i].UniqueContributors
		p.Score = results[i].Score
		p.MatchedAmount = results[i].MatchedAmount
		saveProject(p)
	}

	r.UnclaimedRemainder = remainder
	r.Status = StatusFinalized
	saveRound(r)
}

func previewRoundAllocation(r *Round) ([]uint64, []qfmath.ProjectResult, int64, error) {
	var approvedIDs []uint64
	for _, pid := range r.ProjectIDs {
		p := mustGetProject(pid)
		if p.Approved {
			approvedIDs = append(approvedIDs, pid)
		}
	}

	cfg := qfmath.Config{
		Mode:             r.Mode,
		MatchingPool:     r.MatchingPool,
		StartBlock:       r.StartBlock,
		EndBlock:         r.EndBlock,
		ConvictionMaxBPS: r.ConvictionMaxBPS,
		PairwiseM:        r.PairwiseM,
		MaxCapBPS:        r.MaxCapBPS,
	}
	results, remainder, err := qfmath.ComputeAllocation(cfg, approvedIDs, r.Contributions)
	return approvedIDs, results, remainder, err
}
