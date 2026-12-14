package math

import (
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/fp"
)

// Ln2E18 is floor(ln(2) * 1e18).
const Ln2E18 uint64 = 693_147_180_559_945_309

// BpsToE18 converts 1 basis point (0.01% = 1e-4) to 1e18 accumulator scale (1e14).
const BpsToE18 uint64 = fp.AccScale / fp.BpsScale

// ExpNegE18 returns e^(-y/1e18) scaled by 1e18 for 0 <= y < 1e18, using the integer Taylor
// series term_0 = 1e18, term_n = floor(term_{n-1} * y / (1e18 * n)) until a term is 0,
// result = sum(even terms) - sum(odd terms). Inputs >= 1e18 are clamped to 1e18 - 1.
func ExpNegE18(y uint64) uint64 {
	if y == 0 {
		return fp.AccScale
	}
	if y >= fp.AccScale {
		y = fp.AccScale - 1
	}
	pos := fp.AccScale
	var neg uint64
	term := fp.AccScale
	for n := uint64(1); ; n++ {
		t, _ := fp.MulDiv64Floor(term, y, fp.AccScale) // term*y/1e18 <= term, never overflows
		term = t / n
		if term == 0 {
			break
		}
		if n%2 == 1 {
			neg += term
		} else {
			pos += term
		}
	}
	return pos - neg
}

// HalfLifeFactorE18 returns 2^(-r/halfLife) scaled by 1e18 for 0 <= r < halfLife:
// e^(-y/1e18) with y = floor(r * ln2e18 / halfLife).
func HalfLifeFactorE18(r, halfLife int64) uint64 {
	if r <= 0 || halfLife <= 0 {
		return fp.AccScale
	}
	if r >= halfLife {
		r = halfLife - 1
	}
	y, _ := fp.MulDiv64Floor(uint64(r), Ln2E18, uint64(halfLife))
	return ExpNegE18(y)
}

// DecayBaseRate returns base * (1/2)^(dt / halfLife) in pure integer math:
// k = dt / halfLife, r = dt % halfLife, decayed = floor(base * F(r) / 1e18) >> k.
// dt <= 0 or halfLife <= 0 leave the base unchanged; k >= 64 decays to 0.
func DecayBaseRate(base uint64, dt, halfLife int64) uint64 {
	if base == 0 || dt <= 0 || halfLife <= 0 {
		return base
	}
	k := dt / halfLife
	if k >= 64 {
		return 0
	}
	r := dt % halfLife
	f := HalfLifeFactorE18(r, halfLife)
	scaled, _ := fp.MulDiv64Floor(base, f, fp.AccScale) // f <= 1e18
	return scaled >> uint(k)
}

// BaseRateIncrease returns ceil(redeemed * BpsScale / (2 * branchDebt)) in bps, capped at
// BpsScale. branchDebt == 0 returns BpsScale (maximum fee pressure).
func BaseRateIncrease(redeemedAusd, branchDebtAusd uint64) uint64 {
	if redeemedAusd == 0 {
		return 0
	}
	if branchDebtAusd == 0 {
		return fp.BpsScale
	}
	inc, ok := fp.MulDiv64Ceil(redeemedAusd, fp.BpsScale/2, branchDebtAusd)
	if !ok || inc > fp.BpsScale {
		return fp.BpsScale
	}
	return inc
}

// UpdateBaseRateOnRedeem decays the stored base rate over dt and then adds the redemption
// bump: min(DecayBaseRate(base, dt, halfLife) + BaseRateIncrease(redeemed, debt), BpsScale).
func UpdateBaseRateOnRedeem(baseBps uint64, dt, halfLife int64, redeemedAusd, branchDebtAusd uint64) uint64 {
	decayed := DecayBaseRate(baseBps, dt, halfLife)
	s, ok := fp.AddU64(decayed, BaseRateIncrease(redeemedAusd, branchDebtAusd))
	if !ok || s > fp.BpsScale {
		return fp.BpsScale
	}
	return s
}

// RedeemFeeBps returns min(maxFee, max(minFee, minFee + baseBps)).
func RedeemFeeBps(baseBps, minFeeBps, maxFeeBps uint64) uint64 {
	fee, ok := fp.AddU64(minFeeBps, baseBps)
	if !ok {
		fee = fp.MaxUint64
	}
	if fee < minFeeBps {
		fee = minFeeBps
	}
	if fee > maxFeeBps {
		fee = maxFeeBps
	}
	return fee
}

// RedeemFeeAusd returns ceil(ausdAmount * feeBps / BpsScale).
func RedeemFeeAusd(ausdAmount, feeBps uint64) (uint64, bool) {
	return fp.MulDiv64Ceil(ausdAmount, feeBps, fp.BpsScale)
}

// BaseRateIncreaseE18 returns ceil(redeemed * 0.5e18 / branchDebt) at 1e18 scale,
// clamped to AccScale (1e18). Prevents 1-micro-aUSD dust redemptions from adding >= 1 bps.
func BaseRateIncreaseE18(redeemedAusd, branchDebtAusd uint64) uint64 {
	if redeemedAusd == 0 {
		return 0
	}
	if branchDebtAusd == 0 {
		return fp.AccScale
	}
	inc, ok := fp.MulDiv64Ceil(redeemedAusd, fp.AccScale/2, branchDebtAusd)
	if !ok || inc > fp.AccScale {
		return fp.AccScale
	}
	return inc
}

// UpdateBaseRateE18OnRedeem decays baseE18 over dt and adds BaseRateIncreaseE18,
// clamping the stored base rate to maxBaseE18 (defaults to AccScale if 0) to
// eliminate multi-day post-redemption fee overhang above the max fee cap.
func UpdateBaseRateE18OnRedeem(baseE18 uint64, dt, halfLife int64, redeemedAusd, branchDebtAusd, maxBaseE18 uint64) uint64 {
	if maxBaseE18 == 0 || maxBaseE18 > fp.AccScale {
		maxBaseE18 = fp.AccScale
	}
	decayed := DecayBaseRate(baseE18, dt, halfLife)
	inc := BaseRateIncreaseE18(redeemedAusd, branchDebtAusd)
	s, ok := fp.AddU64(decayed, inc)
	if !ok || s > maxBaseE18 {
		return maxBaseE18
	}
	return s
}

// BaseRateE18ToBpsCeil converts a 1e18 base rate to basis points rounded up.
func BaseRateE18ToBpsCeil(baseE18 uint64) uint64 {
	bps, _ := fp.CeilDiv64(baseE18, BpsToE18)
	return bps
}

// RedeemFeeBpsFromE18 returns min(maxFee, max(minFee, minFee + ceil(baseE18 / 1e14))).
func RedeemFeeBpsFromE18(baseE18, minFeeBps, maxFeeBps uint64) uint64 {
	return RedeemFeeBps(BaseRateE18ToBpsCeil(baseE18), minFeeBps, maxFeeBps)
}
