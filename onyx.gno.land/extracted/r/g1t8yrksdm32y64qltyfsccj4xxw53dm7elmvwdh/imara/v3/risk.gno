package imara

import (
	"chain"
	"chain/runtime"
	"strconv"
)

// Next-version safety rules (Kene, 28 Dec 2026): a system-wide brake, a
// redemption fee that rises with redemptions and falls back over hours,
// redemptions open down to 110% backing, and a 20% treasury share of fees.

const (
	RedemptionMinTCRBps uint64 = 11_000 // redemptions stop below 110% system backing
	ppb                 uint64 = 1_000_000_000
	// Each hour the extra redemption fee keeps 0.5^(1/6) of itself: it halves every 6 hours.
	BaseRateHourlyDecayPPB uint64 = 890_898_718
	BaseRateBeta           uint64 = 2 // redeeming x% of supply adds x/2 % to the fee
	AtRiskWarnBps          uint64 = 1_000 // warn when a loan is within 10 points of the minimum
	// Below 100 IMD of savings shares, the vault's 1 IMD virtual offset would keep
	// more than 1% of each fee, so the savers' share goes to the treasury instead.
	SavingsTreasuryBelowShares uint64 = 100 * SavingsVirtualOffset
)

var (
	baseRatePPB       uint64
	baseRateHeight    int64
	treasuryGNOT      uint64 // redemption-fee GNOT owed to the treasury, claimed with ClaimTreasury
	treasuryIMDTotal  uint64 // borrow-fee IMD minted to the treasury so far
	brakeWasOn        bool
	baseRateBeta      uint64 // BaseRateBeta in every deployed instance; 0 only in the inherited tests
)

func resetRisk() {
	baseRatePPB, baseRateHeight, treasuryGNOT, treasuryIMDTotal, brakeWasOn = 0, 0, 0, 0, false
	baseRateBeta = BaseRateBeta
}

// --- brake ---------------------------------------------------------------

// tcrWith returns system backing after replacing the trove old with next.
func tcrWith(old, next Trove, price uint64) uint64 {
	coll := add(totalCollateral-old.Collateral, next.Collateral)
	debt := add(totalDebt-old.Debt, next.Debt)
	if debt == 0 {
		return ^uint64(0)
	}
	return icr(coll, debt, price)
}

// checkBrake runs before an action that adds risk. Below the brake line, a new
// loan must itself sit at or above the line, and borrowing more or withdrawing
// collateral is refused. Repaying, adding collateral and liquidating never
// come here.
func checkBrake(old, next Trove, price uint64, opening bool) {
	if tcrWith(old, next, price) >= brakeBps {
		return
	}
	if opening && icr(next.Collateral, next.Debt, price) >= brakeBps {
		return
	}
	panic(ErrBrake)
}

// BrakeOn uses the same price as the brake check: the lower of the published
// price and the posters' fresh value.
func BrakeOn() bool {
	price, ok := lowerPrice()
	if !ok || totalDebt == 0 {
		return false
	}
	return icr(totalCollateral, totalDebt, price) < brakeBps
}

func lowerPrice() (uint64, bool) {
	p, ok, _ := OraclePrice()
	t, tok := priceSource.Target()
	if !ok || !tok {
		return 0, false
	}
	if t < p {
		return t, true
	}
	return p, true
}

// --- fee split -----------------------------------------------------------

func splitFee(fee uint64) (toTreasury, rest uint64) {
	if treasury == "" || treasuryShareBps == 0 {
		return 0, fee
	}
	toTreasury = mulDiv(fee, treasuryShareBps, 10000)
	return toTreasury, fee - toTreasury
}

// payBorrowFee mints the treasury's share to the treasury and the rest to savings.
func payBorrowFee(cur realm, fee uint64) {
	cut, rest := splitFee(fee)
	if cut > 0 {
		mint(cur, treasury, cut)
		treasuryIMDTotal = add(treasuryIMDTotal, cut)
		chain.Emit("treasury_fee", "asset", "IMD", "amount", u(cut))
	}
	// The vault's virtual offset owns a slice of anything paid into it, and
	// nobody can ever withdraw that slice. So savers get the part their real
	// shares can claim, and the offset's part goes to the treasury: all of it
	// while nobody saves, almost none once savings are well above the offset.
	toSavers := rest
	if treasury != "" && totalSavingsShares < SavingsTreasuryBelowShares {
		toSavers = 0
		if extra := rest; extra > 0 {
			mint(cur, treasury, extra)
			treasuryIMDTotal = add(treasuryIMDTotal, extra)
			chain.Emit("treasury_fee", "asset", "IMD", "amount", u(extra), "reason", "unclaimable by savers")
		}
	}
	mintSavingsFee(cur, toSavers, addUint(totalSavingsFees, toSavers))
}

// payRedemptionFee keeps the treasury's share of a GNOT redemption fee for the
// treasury to claim, and gives the rest to Stability Pool depositors. With the
// pool empty, the whole fee goes to the treasury instead of being stuck.
func payRedemptionFee(fee uint64) {
	cut, rest := splitFee(fee)
	if spTotal == 0 && treasury != "" {
		cut, rest = fee, 0
	}
	if cut > 0 {
		treasuryGNOT = add(treasuryGNOT, cut)
		chain.Emit("treasury_fee", "asset", "GNOT", "amount", u(cut))
	}
	distributeSP(rest)
}

func TreasuryGNOT() uint64     { return treasuryGNOT }
func TreasuryIMDTotal() uint64 { return treasuryIMDTotal }

// ClaimTreasury sends the treasury its GNOT. Only the treasury address may call.
func ClaimTreasury(cur realm) uint64 {
	noSend(cur)
	who := cur.Previous().Address()
	if treasury == "" || who != treasury {
		panic(ErrNotTreasury)
	}
	amount := treasuryGNOT
	if amount == 0 {
		panic(ErrAmountZero)
	}
	treasuryGNOT = 0
	chain.Emit("treasury_claim", "to", string(who), "amount_ugnot", u(amount))
	sendGNOT(cur, who, amount)
	return amount
}

// --- rising redemption fee -----------------------------------------------

func pow(basePPB uint64, n uint64) uint64 {
	result := ppb
	for n > 0 {
		if n&1 == 1 {
			result = mulDiv(result, basePPB, ppb)
		}
		basePPB = mulDiv(basePPB, basePPB, ppb)
		n >>= 1
	}
	return result
}

// decayedBaseRate returns the extra fee after whole hours of decay, and the
// height those hours end at (so part-hours are never lost).
func decayedBaseRate(now int64) (uint64, int64) {
	if baseRatePPB == 0 || now <= baseRateHeight {
		return baseRatePPB, baseRateHeight
	}
	hours := uint64((now - baseRateHeight) / BlocksPerHour)
	if hours > 1000 {
		return 0, now
	}
	return mulDiv(baseRatePPB, pow(BaseRateHourlyDecayPPB, hours), ppb), baseRateHeight + int64(hours)*BlocksPerHour
}

func feeRatePPB(base uint64) uint64 {
	r := add(redemptionFeeBps*100_000, base)
	if r > ppb {
		return ppb
	}
	return r
}

// RedemptionRateBps is the fee a small redemption would pay now, rounded up.
func RedemptionRateBps() uint64 {
	base, _ := decayedBaseRate(runtime.ChainHeight())
	return mulDivUp(feeRatePPB(base), 10000, ppb)
}

// nextBaseRate decays the extra fee, then adds half the share of IMD supply
// being redeemed. It changes nothing; commitBaseRate stores the result.
func nextBaseRate(redeemed, supply uint64) (uint64, int64) {
	now := runtime.ChainHeight()
	base, at := decayedBaseRate(now)
	if supply > 0 && baseRateBeta > 0 {
		base = add(base, mulDiv(redeemed, ppb, supply)/baseRateBeta)
	}
	if base > ppb {
		base = ppb
	}
	if baseRatePPB == 0 {
		at = now
	}
	return base, at
}

func commitBaseRate(base uint64, at int64) {
	baseRatePPB, baseRateHeight = base, at
	chain.Emit("redemption_base_rate", "base_rate_ppb", u(base), "height", strconv.FormatInt(runtime.ChainHeight(), 10))
}

// --- alerts --------------------------------------------------------------

// observe emits warnings after a price-using action: the brake turning on or
// off, and the riskiest loan when it is liquidatable or close to it.
func observe(price uint64) {
	on := BrakeOn()
	if on != brakeWasOn {
		brakeWasOn = on
		if on {
			chain.Emit("brake_on", "brake_bps", u(brakeBps))
		} else {
			chain.Emit("brake_off", "brake_bps", u(brakeBps))
		}
	}
	if troveIndex.Size() == 0 {
		return
	}
	_, value := troveIndex.GetByIndex(0)
	who := value.(address)
	t := GetTrove(who)
	ratio := icr(t.Collateral, t.Debt, price)
	if ratio < add(mcrBps, AtRiskWarnBps) {
		chain.Emit("trove_at_risk", "owner", string(who), "icr_bps", u(ratio), "liquidatable", boolString(ratio < mcrBps))
	}
}

// --- read-only health checks for alert services --------------------------

// Health is a snapshot for alert services and the keeper bot. tcr is 0 when
// there is no price or no debt.
func Health() (priceOK bool, price uint64, tcr uint64, brakeOn bool, paused bool, unavailableSince int64, debt uint64, debtLimit uint64) {
	price, priceOK, _ = OraclePrice()
	if priceOK && totalDebt > 0 {
		tcr = icr(totalCollateral, totalDebt, price)
		brakeOn = BrakeOn()
	}
	return priceOK, price, tcr, brakeOn, Paused(), priceSource.UnavailableSince(), totalDebt, debtCap
}

// RiskiestTroves lists up to n owners with the lowest collateral ratios at the
// current price (n at most MaxRedeemTroves), with their ratios in bps. With no
// price it lists owners in index order and ratios of 0.
func RiskiestTroves(n int) ([]address, []uint64) {
	if n > MaxRedeemTroves {
		n = MaxRedeemTroves
	}
	price, ok, _ := OraclePrice()
	owners, ratios := []address{}, []uint64{}
	for i := 0; i < n && i < troveIndex.Size(); i++ {
		_, value := troveIndex.GetByIndex(i)
		who := value.(address)
		r := uint64(0)
		if ok {
			t := GetTrove(who)
			r = icr(t.Collateral, t.Debt, price)
		}
		owners, ratios = append(owners, who), append(ratios, r)
	}
	return owners, ratios
}
