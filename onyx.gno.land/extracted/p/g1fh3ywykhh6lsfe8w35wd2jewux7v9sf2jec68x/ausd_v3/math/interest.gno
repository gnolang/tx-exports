package math

import (
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/types"
)

// interestDenom = BpsScale * SecPerYear = 315_360_000_000.
const interestDenom uint64 = fp.BpsScale * fp.SecPerYear

// AccruedInterest returns ceil(principal * annualRateBps * dt / (BpsScale * SecPerYear)).
// dt <= 0 accrues nothing. ok=false if the result does not fit in uint64.
func AccruedInterest(principal, annualRateBps uint64, dt int64) (uint64, bool) {
	if dt <= 0 || principal == 0 || annualRateBps == 0 {
		return 0, true
	}
	pr := types_v2.Mul64(principal, annualRateBps)
	return fp.MulDivU128x64ToU64Ceil(pr, uint64(dt), interestDenom)
}

// TotalDebt returns principal + pendingRedistDebt + accruedInterest (overflow-checked).
func TotalDebt(principal, pendingRedistDebt, accruedInterest uint64) (uint64, bool) {
	s, ok := fp.AddU64(principal, pendingRedistDebt)
	if !ok {
		return 0, false
	}
	return fp.AddU64(s, accruedInterest)
}

// VaultTotalDebt computes the full effective debt of a vault at time now.
func VaultTotalDebt(principal, pendingRedistDebt, annualRateBps uint64, lastInterestTime, now int64) (uint64, bool) {
	interest, ok := AccruedInterest(principal, annualRateBps, now-lastInterestTime)
	if !ok {
		return 0, false
	}
	return TotalDebt(principal, pendingRedistDebt, interest)
}

// WeightedDebtRate returns debt * rateBps as U128 (branch aggregate sum term).
func WeightedDebtRate(debt, rateBps uint64) types_v2.U128 {
	return types_v2.Mul64(debt, rateBps)
}

// AggregateInterest returns ceil(sum(debt_i * rate_i) * dt / (BpsScale * SecPerYear)) for a
// branch-level weighted-average accrual. dt <= 0 accrues nothing.
func AggregateInterest(weightedDebtRateSum types_v2.U128, dt int64) (uint64, bool) {
	if dt <= 0 || weightedDebtRateSum.IsZero() {
		return 0, true
	}
	return fp.MulDivU128x64ToU64Ceil(weightedDebtRateSum, uint64(dt), interestDenom)
}

// AggregateInterestFloorWithRem computes floor((sum(debt_i * rate_i) * dt + carry) / (BpsScale * SecPerYear))
// and the new remainder carry so continuous branch-level streaming never exceeds vault-level accrued totals.
func AggregateInterestFloorWithRem(weightedDebtRateSum types_v2.U128, dt int64, carry uint64) (uint64, uint64, bool) {
	if dt <= 0 || weightedDebtRateSum.IsZero() {
		return 0, carry, true
	}
	return fp.MulDivU128x64AddRemToU64Floor(weightedDebtRateSum, uint64(dt), carry, interestDenom)
}

// AccrueBorrowIndex grows a 1e18-scaled index by simple interest over dt:
// ceil(index * (BpsScale*SecPerYear + rateBps*dt) / (BpsScale*SecPerYear)).
func AccrueBorrowIndex(index types_v2.U128, rateBps uint64, dt int64) (types_v2.U128, bool) {
	if dt <= 0 || rateBps == 0 {
		return index, true
	}
	growth, ok := fp.MulU64(rateBps, uint64(dt))
	if !ok {
		return types_v2.U128{}, false
	}
	factor, ok := fp.AddU64(interestDenom, growth)
	if !ok {
		return types_v2.U128{}, false
	}
	return fp.MulDivU128x64Ceil(index, factor, interestDenom)
}

// InRateCooldown reports whether a rate change at now is inside the cooldown window.
func InRateCooldown(now, lastRateChangeTime, cooldownSec int64) bool {
	if cooldownSec <= 0 {
		return false
	}
	return now-lastRateChangeTime < cooldownSec
}

// RateChangeFee returns the upfront anti-spam fee for changing a vault's rate inside the
// cooldown window: ceil(totalDebt * max(oldRateBps, newRateBps) * cooldownSec / (BpsScale * SecPerYear)).
// Charging on max(old, new) prevents jumping up on redemption risk and dropping back to 0.5% for pennies.
// Returns 0 outside the cooldown window.
func RateChangeFee(totalDebtAusd, oldRateBps, newRateBps uint64, now, lastRateChangeTime, cooldownSec int64) (uint64, bool) {
	if !InRateCooldown(now, lastRateChangeTime, cooldownSec) {
		return 0, true
	}
	effRate := fp.MaxU64(oldRateBps, newRateBps)
	return AccruedInterest(totalDebtAusd, effRate, cooldownSec)
}

// SplitFee splits interest / rate-change revenue 75% SP / 15% Reserve / 10% Ecosystem.
// SP and Ecosystem shares are floored; rounding dust goes to the Protocol Reserve so
// sp + reserve + eco == fee exactly.
func SplitFee(fee uint64) (sp, reserve, eco uint64) {
	sp, _ = fp.MulDiv64Floor(fee, types.FeeShareSPBps, fp.BpsScale)
	eco, _ = fp.MulDiv64Floor(fee, types.FeeShareEcosystemBps, fp.BpsScale)
	reserve = fee - sp - eco
	return sp, reserve, eco
}

// ApplyBpsFloor returns floor(amount * bps / BpsScale).
func ApplyBpsFloor(amount, bps uint64) (uint64, bool) {
	return fp.MulDiv64Floor(amount, bps, fp.BpsScale)
}

// ApplyBpsCeil returns ceil(amount * bps / BpsScale).
func ApplyBpsCeil(amount, bps uint64) (uint64, bool) {
	return fp.MulDiv64Ceil(amount, bps, fp.BpsScale)
}
