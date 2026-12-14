package math

import (
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v2/fp"
)

// Ln2E18 is floor(ln(2) * 1e18).
const Ln2E18 uint64 = 693_147_180_559_945_309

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
