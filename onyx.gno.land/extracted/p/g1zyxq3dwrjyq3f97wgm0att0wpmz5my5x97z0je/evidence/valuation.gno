package evidence

// Factor weights in integer basis points (sum strictly == 10000 == 100.00%).
const (
	WeightTVLBps           int64 = 2000
	WeightRevenueBps       int64 = 1800
	WeightGrowthBps        int64 = 1400
	WeightUsersBps         int64 = 1200
	WeightRetentionBps     int64 = 1000
	WeightAuditSecurityBps int64 = 1000
	WeightTokenomicsBps    int64 = 800
	WeightEcosystemBps     int64 = 800
)

// MulDivBps computes exact mathematical floor(amount * bps / 10000) without intermediate
// int64 overflow for |amount| <= 9e14 and |bps| <= 100000.
// Panics if inputs exceed safe overflow bounds.
func MulDivBps(amount, bps int64) int64 {
	const (
		maxSafeAmount int64 = 900000000000000 // 9e14
		maxSafeBps    int64 = 100000
	)
	if amount > maxSafeAmount || amount < -maxSafeAmount {
		panic("evidence: MulDivBps amount exceeds safe int64 range")
	}
	if bps > maxSafeBps || bps < -maxSafeBps {
		panic("evidence: MulDivBps bps exceeds safe int64 range")
	}

	q := amount / BpsScale
	r := amount % BpsScale
	prodR := r * bps
	// Truncation-toward-zero quotient:
	res := q*bps + prodR/BpsScale
	rem := prodR % BpsScale
	// Convert truncation-toward-zero to mathematical floor (toward -infinity):
	if rem < 0 {
		res--
	}
	return res
}

// ValidateFactors ensures all 8 factors lie in [0, 10000].
func ValidateFactors(f ValuationFactors) error {
	vals := [8]int64{
		f.TVLBps,
		f.RevenueBps,
		f.GrowthBps,
		f.UsersBps,
		f.RetentionBps,
		f.AuditSecurityBps,
		f.TokenomicsBps,
		f.EcosystemBps,
	}
	for _, v := range vals {
		if v < 0 || v > BpsScale {
			return ErrInvalidFactor
		}
	}
	return nil
}

// CompositeScoreBps returns the weighted 8-factor composite score in [0, 10000].
func CompositeScoreBps(f ValuationFactors) (int64, error) {
	if err := ValidateFactors(f); err != nil {
		return 0, err
	}
	weighted := f.TVLBps*WeightTVLBps +
		f.RevenueBps*WeightRevenueBps +
		f.GrowthBps*WeightGrowthBps +
		f.UsersBps*WeightUsersBps +
		f.RetentionBps*WeightRetentionBps +
		f.AuditSecurityBps*WeightAuditSecurityBps +
		f.TokenomicsBps*WeightTokenomicsBps +
		f.EcosystemBps*WeightEcosystemBps
	return weighted / BpsScale, nil
}

// ScoreProtocol computes the deterministic fundamental multiplier and implied FDV (USD)
// using pure integer basis-point math (zero floating-point operations).
//
// Formula:
//   CompositeBps  = sum(factor_i * weight_i) / 10000        in [0, 10000]
//   MultiplierBps = 7500 + (CompositeBps * 5000) / 10000    in [7500, 12500] (0.75x .. 1.25x)
//   FullLaunchFDV = MulDivBps(baseFDVUSD, MultiplierBps)
//   ImpliedFDVUSD = MulDivBps(FullLaunchFDV, tgeProbBps)
func ScoreProtocol(baseFDVUSD int64, f ValuationFactors, tgeProbBps int64) (ValuationResult, error) {
	if baseFDVUSD <= 0 || baseFDVUSD > MaxBaseFDVUSD {
		return ValuationResult{}, ErrInvalidBaseFDV
	}
	if tgeProbBps < MinTGEProbBps || tgeProbBps > MaxTGEProbBps {
		return ValuationResult{}, ErrInvalidTGEProb
	}
	comp, err := CompositeScoreBps(f)
	if err != nil {
		return ValuationResult{}, err
	}
	mult := int64(7500) + (comp*5000)/BpsScale
	fullFDV := MulDivBps(baseFDVUSD, mult)
	implied := MulDivBps(fullFDV, tgeProbBps)
	return ValuationResult{
		CompositeBps:  comp,
		MultiplierBps: mult,
		FullLaunchFDV: fullFDV,
		TGEProbBps:    tgeProbBps,
		ImpliedFDVUSD: implied,
	}, nil
}

// EvidenceShiftBps computes the signed TGE probability delta (in basis points) induced by a
// single verified evidence item given its verdict, confidence, and frozen signal weight (0..10000).
func EvidenceShiftBps(verdict string, confidenceBps, signalWeightBps int64) (int64, error) {
	if confidenceBps < 0 || confidenceBps > BpsScale {
		return 0, ErrInvalidConfidence
	}
	if signalWeightBps < 0 || signalWeightBps > BpsScale {
		return 0, ErrInvalidFactor
	}
	switch verdict {
	case VerdictConfirmed:
		raw := (MaxConfirmedShiftBps * confidenceBps) / BpsScale
		return (raw * signalWeightBps) / BpsScale, nil
	case VerdictRefuted:
		raw := (MaxRefutedShiftBps * confidenceBps) / BpsScale
		return -((raw * signalWeightBps) / BpsScale), nil
	case VerdictUncertain:
		return 0, nil
	default:
		return 0, ErrInvalidVerdict
	}
}

// ClampTGEProb bounds any TGE probability into [MinTGEProbBps, MaxTGEProbBps].
func ClampTGEProb(bps int64) int64 {
	if bps < MinTGEProbBps {
		return MinTGEProbBps
	}
	if bps > MaxTGEProbBps {
		return MaxTGEProbBps
	}
	return bps
}

// EvidenceSignal carries a frozen verified evidence projection used for deterministic replay.
type EvidenceSignal struct {
	Verdict         string
	ConfidenceBps   int64
	SignalWeightBps int64
}

// ReplayValuation deterministically replays ordered VERIFIED evidence signals from
// a starting TGE probability (either initial baseline or finalized archived TGE base).
// DeltaTGEProbBps and DeltaFDVUSD are reported relative to initialBaselineTGEBps.
func ReplayValuation(
	baseFDVUSD int64,
	f ValuationFactors,
	initialBaselineTGEBps int64,
	replayStartTGEBps int64,
	signals []EvidenceSignal,
) (ValuationResult, error) {
	baseRes, err := ScoreProtocol(baseFDVUSD, f, initialBaselineTGEBps)
	if err != nil {
		return ValuationResult{}, err
	}
	if replayStartTGEBps < MinTGEProbBps || replayStartTGEBps > MaxTGEProbBps {
		return ValuationResult{}, ErrInvalidTGEProb
	}
	tge := replayStartTGEBps
	for _, sig := range signals {
		delta, err := EvidenceShiftBps(sig.Verdict, sig.ConfidenceBps, sig.SignalWeightBps)
		if err != nil {
			return ValuationResult{}, err
		}
		tge = ClampTGEProb(tge + delta)
	}
	finalRes, err := ScoreProtocol(baseFDVUSD, f, tge)
	if err != nil {
		return ValuationResult{}, err
	}
	finalRes.DeltaTGEProbBps = finalRes.TGEProbBps - baseRes.TGEProbBps
	finalRes.DeltaFDVUSD = finalRes.ImpliedFDVUSD - baseRes.ImpliedFDVUSD
	return finalRes, nil
}
