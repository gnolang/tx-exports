// Package cdpmath is the pure-math core of the v2 bank: a GNOT-backed WUSD
// CDP. It holds every number the solvency depends on, with no state, no
// caller context and no chain access, so the realm can stay a thin shell and
// the math can be tested and cross-checked on its own.
//
// UNITS (all int64, no floats):
//   - WUSD amounts are micro-WUSD: 1 WUSD = 1e6 units.
//   - GNOT amounts are ugnot: 1 GNOT = 1e6 units.
//   - Prices are micro-USD per 1 GNOT, the scale of the waag oracle.
//
// MODEL:
//   - Minimum collateral ratio 200 percent, liquidation threshold 160 percent.
//   - 1 percent minting fee, charged once at mint and added to the debt.
//   - 10 percent liquidation penalty, 50 percent close factor.
//   - 90/10 fee split to the savings pool and the reserve, with the pool's
//     cumulative excess capped so every multiplication stays inside int64.
//
// OVERFLOW DISCIPLINE. Every product is bounded by the constants below or by
// an invariant the caller enforces, and the bound is written next to the
// multiplication it protects. Values are at most 1e16 micro-USD; ratio
// products use split multiplication; share products use the pool invariant
// poolWusd >= totalShares and the excess cap.
package cdpmath

// ---- scales ---------------------------------------------------------------

const (
	// MicroScale converts whole units to micro units and is the price
	// divisor: value = ugnot * price / MicroScale.
	MicroScale = int64(1000000)

	// BpsScale is the basis-point denominator: 100 percent = 10000 bps.
	BpsScale = int64(10000)
)

// ---- product parameters ---------------------------------------------------

const (
	// MinCollateralRatioBps is the minimum collateral ratio: 200 percent.
	MinCollateralRatioBps = int64(20000)

	// LiquidationThresholdBps is the collateral ratio below which a
	// position is liquidatable: 160 percent. At exactly 160 percent the
	// position is healthy.
	LiquidationThresholdBps = int64(16000)

	// LiquidationPenaltyBps is the liquidator's bonus: 10 percent of the
	// repaid value, paid in GNOT at the oracle price.
	LiquidationPenaltyBps = int64(1000)

	// CloseFactorBps caps one liquidation at 50 percent of the debt.
	CloseFactorBps = int64(5000)

	// MintingFeeBps is the one-time fee: 1 percent of the WUSD minted.
	MintingFeeBps = int64(100)

	// SavingsShareBps and ReserveShareBps split each fee 90/10.
	SavingsShareBps = int64(9000)
	ReserveShareBps = int64(1000)
)

// ---- caps ----------------------------------------------------------------

const (
	// MinAmountMicroWUSD is the smallest legal WUSD operation: 1 WUSD.
	// It keeps dust debts from making the close factor round to zero.
	MinAmountMicroWUSD = int64(1000000)

	// MaxAmountMicroWUSD is the largest single WUSD operation: 1,000
	// WUSD, the per-user debt cap.
	MaxAmountMicroWUSD = int64(1000000000)

	// DebtCeilingMicroWUSD caps system-wide debt: 5,000 WUSD.
	DebtCeilingMicroWUSD = int64(5000000000)

	// PerUserDebtCapMicroWUSD caps one position: 1,000 WUSD.
	PerUserDebtCapMicroWUSD = int64(1000000000)

	// MinCollateralUgnot is the smallest legal collateral move: 1 GNOT.
	MinCollateralUgnot = int64(1000000)

	// MaxCollateralUgnot caps one position at 1,000,000 GNOT. The value
	// product stays below 1e16 with MaxPriceMicroUSD.
	MaxCollateralUgnot = int64(1000000000000)

	// MaxPriceMicroUSD caps the price the math will accept: $10,000 per
	// GNOT. The oracle's own guard is lower; this is a second wall.
	MaxPriceMicroUSD = int64(10000000000)

	// MaxPoolExcessMicroWUSD caps the savings pool's cumulative fee
	// excess: 1,000 WUSD. The cap is what bounds the share
	// multiplications: shares*d <= 5e9 * 1e9 = 5e18.
	MaxPoolExcessMicroWUSD = int64(1000000000)

	// MaxTotalShares caps savings shares at 5,000 WUSD at a 1:1 price.
	MaxTotalShares = int64(5000000000)

	// MaxPoolWusdMicro is the largest pool balance: debt ceiling plus the
	// excess cap. It is the validation bound for pool reads.
	MaxPoolWusdMicro = DebtCeilingMicroWUSD + MaxPoolExcessMicroWUSD

	// NoDebtHealthFactor100 is the sentinel for a zero-debt position.
	NoDebtHealthFactor100 = int64(1000000)
)

// ---- validation ----------------------------------------------------------

// MustValidAmount panics unless a is a legal WUSD operation amount.
func MustValidAmount(a int64) {
	if a < MinAmountMicroWUSD || a > MaxAmountMicroWUSD {
		panic("cdpmath: amount must be >= 1 WUSD and <= 1,000 WUSD")
	}
}

// MustValidCollateral panics unless c is zero or a legal collateral amount.
// An empty position is legal; a nonzero position must be at least 1 GNOT.
func MustValidCollateral(c int64) {
	if c < 0 || c > MaxCollateralUgnot {
		panic("cdpmath: collateral out of range")
	}
	if c > 0 && c < MinCollateralUgnot {
		panic("cdpmath: collateral must be zero or >= 1 GNOT")
	}
}

// MustValidPrice panics unless p is a price the bank will compute on.
func MustValidPrice(p int64) {
	if p <= 0 || p > MaxPriceMicroUSD {
		panic("cdpmath: price must be > 0 and <= MaxPriceMicroUSD")
	}
}

// MustValidDebt panics unless d is a legal system-wide debt total.
func MustValidDebt(d int64) {
	if d < 0 || d > DebtCeilingMicroWUSD {
		panic("cdpmath: debt out of range")
	}
}

// MustValidPool panics unless p is a legal pool balance.
func MustValidPool(p int64) {
	if p < 0 || p > MaxPoolWusdMicro {
		panic("cdpmath: pool out of range")
	}
}

// MustValidShares panics unless s is a legal share total.
func MustValidShares(s int64) {
	if s < 0 || s > MaxTotalShares {
		panic("cdpmath: shares out of range")
	}
}

// ---- split multiplication ------------------------------------------------

// mulDivFloor returns a*b/c, floored, for the bounded ratio products in this
// package. It splits around c so a*b never has to fit in int64.
//
// Callers pass small b (a basis-point numerator or penalty numerator) and a
// bounded by the caps above, so a/c*b and (a%c)*b both stay inside int64.
func mulDivFloor(a, b, c int64) int64 {
	if a < 0 || b < 0 || c <= 0 {
		panic("cdpmath: mulDivFloor invalid operand")
	}
	return a/c*b + a%c*b/c
}

// ceilDiv returns a/b rounded up, for positive operands.
func ceilDiv(a, b int64) int64 {
	if a < 0 || b <= 0 {
		panic("cdpmath: ceilDiv invalid operand")
	}
	return (a + b - 1) / b
}

// ---- valuation -----------------------------------------------------------

// CollateralValueMicroUSD converts GNOT to micro-USD at the oracle price,
// floored. The product is split around MicroScale so it cannot overflow:
//
//	collateral/1e6 * price        <= 1e6 * 1e10 = 1e16
//	collateral%1e6 * price / 1e6  <  1e6 * 1e10 / 1e6 = 1e10
func CollateralValueMicroUSD(collateralUgnot, priceMicroUSD int64) int64 {
	MustValidCollateral(collateralUgnot)
	MustValidPrice(priceMicroUSD)
	return collateralUgnot/MicroScale*priceMicroUSD +
		collateralUgnot%MicroScale*priceMicroUSD/MicroScale
}

// ---- minting fee ---------------------------------------------------------

// MintingFeeMicroWUSD returns the one-time fee on a mint, rounded up.
// fee = ceil(amount * 100 / 10000) = ceil(amount / 100).
func MintingFeeMicroWUSD(amountMicroWUSD int64) int64 {
	MustValidAmount(amountMicroWUSD)
	return ceilDiv(amountMicroWUSD*MintingFeeBps, BpsScale)
}

// DebtAfterMintMicroWUSD returns the debt booked by a mint: the amount the
// minter receives plus the fee. The fee is part of the debt from the start.
func DebtAfterMintMicroWUSD(amountMicroWUSD int64) int64 {
	amount := amountMicroWUSD
	MustValidAmount(amount)
	return amount + MintingFeeMicroWUSD(amount)
}

// ---- risk ----------------------------------------------------------------

// MaxMintMicroWUSD returns the largest mint that keeps the position at or
// above the 200 percent minimum after the fee, clamped by the per-user cap.
//
// limitDebt = value / 2. With room left, amount + ceil(amount/100) <= room,
// so amount <= room*100/101. The floor is one micro away from exact at worst,
// and the realm re-checks the exact debt after the fee.
func MaxMintMicroWUSD(collateralUgnot, priceMicroUSD, existingDebtMicroWUSD int64) int64 {
	MustValidDebt(existingDebtMicroWUSD)
	value := CollateralValueMicroUSD(collateralUgnot, priceMicroUSD)
	limitDebt := value / 2
	if existingDebtMicroWUSD >= limitDebt {
		return 0
	}
	room := limitDebt - existingDebtMicroWUSD
	userRoom := PerUserDebtCapMicroWUSD - existingDebtMicroWUSD
	if userRoom < room {
		room = userRoom
	}
	if room <= 0 {
		return 0
	}
	// room <= 1e9, so room*10000 <= 1e13.
	return room * BpsScale / (BpsScale + MintingFeeBps)
}

// HealthFactor100 returns the health factor scaled by 100. 100 = 1.00, the
// liquidation point at exactly 160 percent collateral. A 200 percent
// position reads 125.
//
// HF100 = value * 0.625 * 100 / debt, computed with a split product.
func HealthFactor100(collateralUgnot, priceMicroUSD, debtMicroWUSD int64) int64 {
	MustValidDebt(debtMicroWUSD)
	if debtMicroWUSD == 0 {
		return NoDebtHealthFactor100
	}
	value := CollateralValueMicroUSD(collateralUgnot, priceMicroUSD)
	// value <= 1e16, so value*0.625 <= 6.25e15 and the *100 stays <= 6.25e17.
	return mulDivFloor(value, BpsScale, LiquidationThresholdBps) * 100 / debtMicroWUSD
}

// IsLiquidatable reports whether value / debt is strictly below 1.6.
// Exactly 160 percent is healthy. The comparison avoids multiplying value by
// 10000, which could overflow; it uses the floor threshold plus its remainder.
func IsLiquidatable(collateralUgnot, priceMicroUSD, debtMicroWUSD int64) bool {
	MustValidDebt(debtMicroWUSD)
	if debtMicroWUSD == 0 {
		return false
	}
	value := CollateralValueMicroUSD(collateralUgnot, priceMicroUSD)
	// debt*16000 <= 5e9*1.6e4 = 8e13.
	scaled := debtMicroWUSD * LiquidationThresholdBps
	threshold := scaled / BpsScale
	if value < threshold {
		return true
	}
	return value == threshold && scaled%BpsScale != 0
}

// MaxRepayableMicroWUSD returns the close-factor cap for one liquidation.
func MaxRepayableMicroWUSD(debtMicroWUSD int64) int64 {
	MustValidDebt(debtMicroWUSD)
	// debt*5000 <= 5e9*5e3 = 2.5e13.
	return debtMicroWUSD * CloseFactorBps / BpsScale
}

// MaxRepayForCollateralMicroWUSD returns the largest repay whose 10 percent
// bonus is fully covered by the remaining collateral, floored, clamped by the
// system debt ceiling so the result is a legal debt operand.
func MaxRepayForCollateralMicroWUSD(collateralUgnot, priceMicroUSD int64) int64 {
	value := CollateralValueMicroUSD(collateralUgnot, priceMicroUSD)
	// value*10000/11000, split so value*10000 never has to fit.
	repay := mulDivFloor(value, BpsScale, BpsScale+LiquidationPenaltyBps)
	if repay > DebtCeilingMicroWUSD {
		return DebtCeilingMicroWUSD
	}
	return repay
}

// SeizeUgnotForRepayMicroWUSD returns the GNOT a liquidator receives for a
// repay: repay value plus the 10 percent penalty, converted at the price,
// floored. The realm caps the repay with MaxRepayForCollateral first, so the
// result cannot exceed the position's collateral.
func SeizeUgnotForRepayMicroWUSD(repayMicroWUSD, priceMicroUSD int64) int64 {
	if repayMicroWUSD <= 0 || repayMicroWUSD > DebtCeilingMicroWUSD {
		panic("cdpmath: repay out of range")
	}
	MustValidPrice(priceMicroUSD)
	// repay <= 5e9, so repay*1.1 <= 5.5e9 and the *1e6 stays <= 5.5e15.
	seizeValue := mulDivFloor(repayMicroWUSD, BpsScale+LiquidationPenaltyBps, BpsScale)
	return seizeValue * MicroScale / priceMicroUSD
}

// GnotForWusdCeil returns the GNOT whose value covers a WUSD amount at the
// price, rounded up. The realm caps the accepted GNOT by the collateral cap
// and refunds any excess value.
func GnotForWusdCeil(wusdMicro, priceMicroUSD int64) int64 {
	if wusdMicro <= 0 || wusdMicro > DebtCeilingMicroWUSD {
		panic("cdpmath: wusd out of range")
	}
	MustValidPrice(priceMicroUSD)
	// wusd <= 5e9, so wusd*1e6 <= 5e15.
	return ceilDiv(wusdMicro*MicroScale, priceMicroUSD)
}

// ---- savings -------------------------------------------------------------

// SplitFeeMicroWUSD splits a minting fee between the savings pool and the
// reserve. While the pool has no shares, the whole fee goes to the reserve so
// the first depositor cannot capture fees earned before they joined. The
// pool's cumulative excess is capped at MaxPoolExcessMicroWUSD; fees that
// would cross the cap go to the reserve.
func SplitFeeMicroWUSD(feeMicroWUSD, poolWusd, totalShares int64) (poolCut, reserveCut int64) {
	if feeMicroWUSD < 0 || feeMicroWUSD > MaxAmountMicroWUSD {
		panic("cdpmath: fee out of range")
	}
	MustValidPool(poolWusd)
	MustValidShares(totalShares)
	if poolWusd < totalShares {
		panic("cdpmath: pool below shares")
	}
	if totalShares == 0 {
		return 0, feeMicroWUSD
	}
	poolCut = feeMicroWUSD * SavingsShareBps / BpsScale
	excess := poolWusd - totalShares
	room := MaxPoolExcessMicroWUSD - excess
	if room < 0 {
		room = 0
	}
	if poolCut > room {
		poolCut = room
	}
	return poolCut, feeMicroWUSD - poolCut
}

// SharesForDeposit returns the shares minted for a WUSD deposit, floored.
//
// With totalShares = poolWusd - d, where d is the cumulative fee excess:
//
//	shares = floor(amount * totalShares / poolWusd)
//	       = amount - ceil(amount * d / poolWusd)
//
// amount and d are each at most 1e9, so the product is at most 1e18.
// Rounding always favors the pool: a depositor can lose less than one
// share's value, never gain one. The realm previews the exact shares
// before the deposit is signed.
func SharesForDeposit(amountMicroWUSD, poolWusd, totalShares int64) int64 {
	MustValidAmount(amountMicroWUSD)
	MustValidPool(poolWusd)
	MustValidShares(totalShares)
	if poolWusd < totalShares {
		panic("cdpmath: pool below shares")
	}
	if totalShares == 0 {
		if poolWusd != 0 {
			panic("cdpmath: pool has WUSD but no shares")
		}
		return amountMicroWUSD
	}
	d := poolWusd - totalShares
	shares := amountMicroWUSD - ceilDiv(amountMicroWUSD*d, poolWusd)
	if shares <= 0 {
		panic("cdpmath: deposit mints zero shares")
	}
	newPool := poolWusd + amountMicroWUSD
	newTotalShares := totalShares + shares
	if newTotalShares > MaxTotalShares {
		panic("cdpmath: share cap exceeded")
	}
	// Deposit rounding adds the floored share discount to the pool's excess.
	// Validate the post-state, not only the inputs, or a legal-looking deposit
	// could cross either bound and make later fee or withdrawal math panic.
	if newPool > MaxPoolWusdMicro {
		panic("cdpmath: pool cap exceeded")
	}
	if newPool-newTotalShares > MaxPoolExcessMicroWUSD {
		panic("cdpmath: pool excess cap exceeded")
	}
	return shares
}

// AmountForWithdraw returns the WUSD paid for shares, floored.
//
// poolWusd = totalShares + d, so:
//
//	amount = floor(shares * poolWusd / totalShares)
//	       = shares + floor(shares * d / totalShares)
//
// shares*d <= 5e9 * 1e9 = 5e18, inside int64. A full exit is exact:
// shares == totalShares returns poolWusd.
func AmountForWithdraw(shares, poolWusd, totalShares int64) int64 {
	MustValidShares(shares)
	MustValidPool(poolWusd)
	MustValidShares(totalShares)
	if totalShares == 0 {
		panic("cdpmath: no shares to redeem")
	}
	if shares > totalShares {
		panic("cdpmath: shares exceed total")
	}
	if poolWusd < totalShares {
		panic("cdpmath: pool below shares")
	}
	d := poolWusd - totalShares
	return shares + shares*d/totalShares
}
