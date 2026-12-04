package cribb

// MILESTONE 01 - UNAUDITED. NOT PRODUCTION READY.
//
// This file uses no imports and only core language features (integers,
// structs, loops). It deliberately avoids math/bits, math/big and
// math/overflow so that it does not depend on which of those exist in a given
// Gno release.

// ---------------------------------------------------------------------------
// 192-bit helpers
// ---------------------------------------------------------------------------

const mask32 uint64 = 0xFFFFFFFF

// u192 is an unsigned 192-bit integer: w2*2^128 + w1*2^64 + w0.
type u192 struct {
	w2 uint64
	w1 uint64
	w0 uint64
}

// mul64 returns the full 128-bit product a*b as (hi, lo).
func mul64(a, b uint64) (uint64, uint64) {
	a0 := a & mask32
	a1 := a >> 32
	b0 := b & mask32
	b1 := b >> 32
	p00 := a0 * b0
	p01 := a0 * b1
	p10 := a1 * b0
	p11 := a1 * b1
	// Each term below is < 2^32, so mid < 3*2^32 and cannot overflow.
	mid := (p00 >> 32) + (p01 & mask32) + (p10 & mask32)
	lo := (p00 & mask32) | (mid << 32)
	hi := p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32)
	return hi, lo
}

// mul128by64 returns (hi:lo) * c as a 192-bit value. It cannot overflow.
func mul128by64(hi, lo, c uint64) u192 {
	h0, l0 := mul64(lo, c)
	h1, l1 := mul64(hi, c)
	w1 := h0 + l1
	var carry uint64
	if w1 < h0 {
		carry = 1
	}
	w2 := h1 + carry
	return u192{w2: w2, w1: w1, w0: l0}
}

func bitAt(n u192, i int) uint64 {
	if i >= 128 {
		return (n.w2 >> uint(i-128)) & 1
	}
	if i >= 64 {
		return (n.w1 >> uint(i-64)) & 1
	}
	return (n.w0 >> uint(i)) & 1
}

func setBit(q u192, i int) u192 {
	if i >= 128 {
		q.w2 |= uint64(1) << uint(i-128)
	} else if i >= 64 {
		q.w1 |= uint64(1) << uint(i-64)
	} else {
		q.w0 |= uint64(1) << uint(i)
	}
	return q
}

// divmod192 returns floor(n/d) and n mod d. d must be non-zero (callers check).
// It is plain binary long division: slow but simple enough to verify by eye.
func divmod192(n u192, d uint64) (u192, uint64) {
	if n.w2 == 0 && n.w1 == 0 {
		return u192{w2: 0, w1: 0, w0: n.w0 / d}, n.w0 % d
	}
	top := 191
	if n.w2 == 0 {
		top = 127
	}
	var q u192
	var r uint64
	for i := top; i >= 0; i-- {
		carry := r >> 63 // bit shifted out of r; true value is then >= 2^64 > d
		r = (r << 1) | bitAt(n, i)
		if carry == 1 || r >= d {
			r -= d // wraps correctly when carry == 1: true result < d < 2^64
			q = setBit(q, i)
		}
	}
	return q, r
}

// mulDivFull computes (a*b*c) / (d1*d2) with a 192-bit numerator and two
// sequential divisions. floor(floor(x/d1)/d2) == floor(x/(d1*d2)), and the
// round-up correction below is exact (the total remainder is non-zero iff
// either partial remainder is non-zero), so both roundings are exact for the
// combined denominator. The final result must fit in uint64.
func mulDivFull(a, b, c, d1, d2 uint64, roundUp bool) (uint64, error) {
	if d1 == 0 || d2 == 0 {
		return 0, ErrDivisionByZero
	}
	h, l := mul64(a, b)
	q := mul128by64(h, l, c)
	var r1 uint64
	var r2 uint64
	if d1 != 1 {
		q, r1 = divmod192(q, d1)
	}
	if d2 != 1 {
		q, r2 = divmod192(q, d2)
	}
	if q.w2 != 0 || q.w1 != 0 {
		return 0, ErrOverflow
	}
	res := q.w0
	if roundUp && (r1 != 0 || r2 != 0) {
		if res == MaxUint64 {
			return 0, ErrOverflow
		}
		res++
	}
	return res, nil
}

// ---------------------------------------------------------------------------
// Checked arithmetic
// ---------------------------------------------------------------------------

// SafeAdd returns a+b or ErrOverflow.
func SafeAdd(a, b uint64) (uint64, error) {
	s := a + b
	if s < a {
		return 0, ErrOverflow
	}
	return s, nil
}

// SafeSub returns a-b or ErrUnderflow if b > a.
func SafeSub(a, b uint64) (uint64, error) {
	if b > a {
		return 0, ErrUnderflow
	}
	return a - b, nil
}

// SafeMul returns a*b or ErrOverflow.
func SafeMul(a, b uint64) (uint64, error) {
	h, l := mul64(a, b)
	if h != 0 {
		return 0, ErrOverflow
	}
	return l, nil
}

// MulDivDown returns floor(a*b/d). The 128-bit intermediate cannot overflow;
// ErrOverflow means the result itself exceeds uint64. d == 0 -> ErrDivisionByZero.
func MulDivDown(a, b, d uint64) (uint64, error) {
	return mulDivFull(a, b, 1, d, 1, false)
}

// MulDivUp returns ceil(a*b/d). Same error behaviour as MulDivDown.
func MulDivUp(a, b, d uint64) (uint64, error) {
	return mulDivFull(a, b, 1, d, 1, true)
}

// ---------------------------------------------------------------------------
// Risk configuration
// ---------------------------------------------------------------------------

// ValidateRiskConfig rejects any configuration that could break the math or
// make liquidation unable to recover debt.
func ValidateRiskConfig(cfg RiskConfig) error {
	if cfg.LtvBps == 0 || cfg.LtvBps > MaxLtvBps {
		return ErrInvalidLtv
	}
	// The threshold must be strictly above the max LTV so a freshly opened
	// position is never instantly liquidatable.
	if cfg.LiquidationThresholdBps <= cfg.LtvBps || cfg.LiquidationThresholdBps > BpsScale {
		return ErrInvalidThreshold
	}
	if cfg.LiquidationBonusBps == 0 || cfg.LiquidationBonusBps > MaxLiquidationBonusBps {
		return ErrInvalidBonus
	}
	// At the threshold, collateral value must still cover debt plus bonus:
	// LT * (1 + bonus) <= 1.  (Both factors are already range-checked, so the
	// multiplication cannot overflow.)
	if cfg.LiquidationThresholdBps*(BpsScale+cfg.LiquidationBonusBps) > BpsScale*BpsScale {
		return ErrLiquidationUnsafe
	}
	if cfg.KinkBps == 0 || cfg.KinkBps >= BpsScale {
		return ErrInvalidKink
	}
	if cfg.BaseRateBps > MaxBorrowRateBps || cfg.SlopeLowBps > MaxBorrowRateBps || cfg.SlopeHighBps > MaxBorrowRateBps {
		return ErrInvalidRate
	}
	if cfg.BaseRateBps+cfg.SlopeLowBps+cfg.SlopeHighBps > MaxBorrowRateBps {
		return ErrInvalidRate
	}
	if cfg.ReserveFactorBps > MaxReserveFactorBps {
		return ErrInvalidReserveFactor
	}
	if cfg.CollateralDecimals > MaxCollateralDecimals {
		return ErrInvalidDecimals
	}
	if cfg.MaxPriceAgeBlocks == 0 || cfg.MaxPriceJumpBps == 0 || cfg.MaxPriceJumpBps > BpsScale {
		return ErrInvalidOracleParams
	}
	if cfg.MinDebtAssets == 0 {
		return ErrInvalidMinDebt
	}
	return nil
}

// CollateralUnit returns 10^decimals (decimals <= 18).
func CollateralUnit(decimals uint8) (uint64, error) {
	if decimals > MaxCollateralDecimals {
		return 0, ErrInvalidDecimals
	}
	unit := uint64(1)
	for i := uint8(0); i < decimals; i++ {
		unit *= 10
	}
	return unit, nil
}

// ---------------------------------------------------------------------------
// Liquidity, utilization, rates
// ---------------------------------------------------------------------------

// AvailableLiquidity returns the lendable cash: TotalSupplyAssets minus
// TotalBorrowAssets, floored at zero (bad debt can make borrows exceed
// supply). Reserves are not lendable and are not included.
func AvailableLiquidity(m Market) uint64 {
	if m.TotalBorrowAssets >= m.TotalSupplyAssets {
		return 0
	}
	return m.TotalSupplyAssets - m.TotalBorrowAssets
}

// Utilization returns borrow/supply in Wad, rounded DOWN, capped at WadScale.
// An empty market (no supply, no borrows) has 0% utilization; a market with
// borrows but no supply is treated as 100% (fail-safe: highest rate).
func Utilization(m Market) uint64 {
	if m.TotalSupplyAssets == 0 {
		if m.TotalBorrowAssets > 0 {
			return WadScale
		}
		return 0
	}
	if m.TotalBorrowAssets >= m.TotalSupplyAssets {
		return WadScale
	}
	u, err := MulDivDown(m.TotalBorrowAssets, WadScale, m.TotalSupplyAssets)
	if err != nil || u > WadScale {
		return WadScale
	}
	return u
}

// BorrowRateWad returns the annual borrow rate in Wad for a utilization in
// Wad. The curve is piecewise linear and continuous at the kink; each linear
// term is rounded DOWN. cfg is validated first.
func BorrowRateWad(cfg RiskConfig, utilWad uint64) (uint64, error) {
	if err := ValidateRiskConfig(cfg); err != nil {
		return 0, err
	}
	if utilWad > WadScale {
		return 0, ErrInvalidUtilization
	}
	kink := cfg.KinkBps * BpsToWad
	base := cfg.BaseRateBps * BpsToWad
	low := cfg.SlopeLowBps * BpsToWad
	high := cfg.SlopeHighBps * BpsToWad
	if utilWad <= kink {
		term, err := MulDivDown(low, utilWad, kink)
		if err != nil {
			return 0, err
		}
		return base + term, nil
	}
	term, err := MulDivDown(high, utilWad-kink, WadScale-kink)
	if err != nil {
		return 0, err
	}
	return base + low + term, nil
}

// ---------------------------------------------------------------------------
// Interest accrual
// ---------------------------------------------------------------------------

// accrueStep applies dt blocks (1..MaxAccrualBlocks) of simple interest at the
// rate implied by the current utilization, and ALWAYS advances
// LastAccrualHeight by dt.
//
// Rounding: rate per block rounds DOWN, interest rounds DOWN, reserve fee
// rounds DOWN. Lenders receive (interest - fee), so
//
//	borrow growth == supply growth + reserve growth      (exactly)
//
// i.e. lenders can never be credited more than borrowers were charged.
func accrueStep(m Market, dt uint64) (Market, error) {
	rate, err := BorrowRateWad(m.Config, Utilization(m))
	if err != nil {
		return m, err
	}
	perBlock := rate / BlocksPerYear
	factor, err := SafeMul(perBlock, dt)
	if err != nil {
		return m, err
	}
	interest, err := MulDivDown(m.TotalBorrowAssets, factor, WadScale)
	if err != nil {
		return m, err
	}
	fee, err := MulDivDown(interest, m.Config.ReserveFactorBps, BpsScale)
	if err != nil {
		return m, err
	}
	lenderInterest := interest - fee // fee <= interest because ReserveFactorBps <= BpsScale
	newBorrow, err := SafeAdd(m.TotalBorrowAssets, interest)
	if err != nil {
		return m, err
	}
	newSupply, err := SafeAdd(m.TotalSupplyAssets, lenderInterest)
	if err != nil {
		return m, err
	}
	newReserves, err := SafeAdd(m.TotalReserves, fee)
	if err != nil {
		return m, err
	}
	newHeight, err := SafeAdd(m.LastAccrualHeight, dt)
	if err != nil {
		return m, err
	}
	m.TotalBorrowAssets = newBorrow
	m.TotalSupplyAssets = newSupply
	m.TotalReserves = newReserves
	m.LastAccrualHeight = newHeight
	return m, nil
}

// AccrueInterest brings a market up to nowHeight.
//
//   - nowHeight < LastAccrualHeight -> ErrHeightRegression.
//   - No borrows: only the height moves (any interval is accepted).
//   - Interval <= MaxAccrualBlocks: one step. If that step would accrue ZERO
//     interest on a non-zero debt, the market is returned UNCHANGED (height
//     not advanced) so the elapsed blocks keep accumulating. Without this rule
//     an attacker could poke the market every block and round interest to
//     zero forever.
//   - Longer intervals are processed in MaxAccrualBlocks chunks (compounding
//     between chunks) up to MaxAccrualChunks chunks; beyond that
//     ErrAccrualTooLong.
//
// On any error the original market is returned unchanged.
func AccrueInterest(m Market, nowHeight uint64) (Market, error) {
	if nowHeight < m.LastAccrualHeight {
		return m, ErrHeightRegression
	}
	dt := nowHeight - m.LastAccrualHeight
	if dt == 0 {
		return m, nil
	}
	if m.TotalBorrowAssets == 0 {
		m.LastAccrualHeight = nowHeight
		return m, nil
	}
	if dt > MaxAccrualBlocks*MaxAccrualChunks {
		return m, ErrAccrualTooLong
	}
	if dt <= MaxAccrualBlocks {
		next, err := accrueStep(m, dt)
		if err != nil {
			return m, err
		}
		if next.TotalBorrowAssets == m.TotalBorrowAssets {
			return m, nil
		}
		return next, nil
	}
	cur := m
	remaining := dt
	for remaining > 0 {
		step := remaining
		if step > MaxAccrualBlocks {
			step = MaxAccrualBlocks
		}
		next, err := accrueStep(cur, step)
		if err != nil {
			return m, err
		}
		cur = next
		remaining -= step
	}
	return cur, nil
}

// ---------------------------------------------------------------------------
// Asset <-> share conversion (virtual shares)
// ---------------------------------------------------------------------------
//
// shares = assets * (totalShares + VirtualShares) / (totalAssets + VirtualAssets)
//
// The virtual offsets make the share price start at 1 asset = VirtualShares
// shares and make "donate assets to inflate the share price" unprofitable
// (see SECURITY_NOTES for the quantified limits). They do NOT protect against
// a realm that derives totals from raw balances; the realm must use internal
// accounting only.

func poolTotals(totalAssets, totalShares uint64) (uint64, uint64, error) {
	ta, err := SafeAdd(totalAssets, VirtualAssets)
	if err != nil {
		return 0, 0, err
	}
	ts, err := SafeAdd(totalShares, VirtualShares)
	if err != nil {
		return 0, 0, err
	}
	return ta, ts, nil
}

// ConvertToSharesDown returns floor(assets * (totalShares+VS) / (totalAssets+VA)).
func ConvertToSharesDown(assets, totalAssets, totalShares uint64) (uint64, error) {
	ta, ts, err := poolTotals(totalAssets, totalShares)
	if err != nil {
		return 0, err
	}
	return MulDivDown(assets, ts, ta)
}

// ConvertToSharesUp returns ceil(assets * (totalShares+VS) / (totalAssets+VA)).
func ConvertToSharesUp(assets, totalAssets, totalShares uint64) (uint64, error) {
	ta, ts, err := poolTotals(totalAssets, totalShares)
	if err != nil {
		return 0, err
	}
	return MulDivUp(assets, ts, ta)
}

// ConvertToAssetsDown returns floor(shares * (totalAssets+VA) / (totalShares+VS)).
func ConvertToAssetsDown(shares, totalAssets, totalShares uint64) (uint64, error) {
	ta, ts, err := poolTotals(totalAssets, totalShares)
	if err != nil {
		return 0, err
	}
	return MulDivDown(shares, ta, ts)
}

// ConvertToAssetsUp returns ceil(shares * (totalAssets+VA) / (totalShares+VS)).
func ConvertToAssetsUp(shares, totalAssets, totalShares uint64) (uint64, error) {
	ta, ts, err := poolTotals(totalAssets, totalShares)
	if err != nil {
		return 0, err
	}
	return MulDivUp(shares, ta, ts)
}

// SharesForSupplyDeposit: shares minted for depositing `assets`. Rounds DOWN
// (depositor never receives more than they paid for). Rejects zero assets and
// any deposit that would mint zero shares (instead of silently taking funds),
// and any deposit that would overflow TotalSupplyShares.
func SharesForSupplyDeposit(m Market, assets uint64) (uint64, error) {
	if assets == 0 {
		return 0, ErrZeroAmount
	}
	s, err := ConvertToSharesDown(assets, m.TotalSupplyAssets, m.TotalSupplyShares)
	if err != nil {
		return 0, err
	}
	if s == 0 {
		return 0, ErrZeroShares
	}
	if _, err := SafeAdd(m.TotalSupplyShares, s); err != nil {
		return 0, err
	}
	if _, err := SafeAdd(m.TotalSupplyAssets, assets); err != nil {
		return 0, err
	}
	return s, nil
}

// SharesForSupplyWithdraw: shares burned to withdraw exactly `assets`. Rounds
// UP (withdrawer never burns fewer shares than the assets are worth).
func SharesForSupplyWithdraw(m Market, assets uint64) (uint64, error) {
	if assets == 0 {
		return 0, ErrZeroAmount
	}
	s, err := ConvertToSharesUp(assets, m.TotalSupplyAssets, m.TotalSupplyShares)
	if err != nil {
		return 0, err
	}
	if s == 0 {
		return 0, ErrZeroShares
	}
	return s, nil
}

// AssetsForSupplyShares: assets a lender's shares can currently redeem for.
// Rounds DOWN.
func AssetsForSupplyShares(m Market, shares uint64) (uint64, error) {
	return ConvertToAssetsDown(shares, m.TotalSupplyAssets, m.TotalSupplyShares)
}

// SharesForBorrow: debt shares recorded for borrowing exactly `assets`. Rounds
// UP (borrower never records less debt than they received).
func SharesForBorrow(m Market, assets uint64) (uint64, error) {
	if assets == 0 {
		return 0, ErrZeroAmount
	}
	s, err := ConvertToSharesUp(assets, m.TotalBorrowAssets, m.TotalBorrowShares)
	if err != nil {
		return 0, err
	}
	if s == 0 {
		return 0, ErrZeroShares
	}
	if _, err := SafeAdd(m.TotalBorrowShares, s); err != nil {
		return 0, err
	}
	if _, err := SafeAdd(m.TotalBorrowAssets, assets); err != nil {
		return 0, err
	}
	return s, nil
}

// SharesForRepay: debt shares burned when repaying `assets`. Rounds DOWN, so
// the repayer never receives more debt relief than they paid for. A repayment
// too small to burn a single share is rejected rather than accepted for
// nothing.
func SharesForRepay(m Market, assets uint64) (uint64, error) {
	if assets == 0 {
		return 0, ErrZeroAmount
	}
	s, err := ConvertToSharesDown(assets, m.TotalBorrowAssets, m.TotalBorrowShares)
	if err != nil {
		return 0, err
	}
	if s == 0 {
		return 0, ErrZeroShares
	}
	return s, nil
}

// DebtAssets: ugnot owed for `borrowShares`. Rounds UP.
func DebtAssets(m Market, borrowShares uint64) (uint64, error) {
	return ConvertToAssetsUp(borrowShares, m.TotalBorrowAssets, m.TotalBorrowShares)
}

// ---------------------------------------------------------------------------
// Oracle price validation
// ---------------------------------------------------------------------------

// ValidatePrice applies SANITY checks to a proposed price observation:
//
//   - zero price rejected;
//   - Height in the future (> nowHeight) rejected;
//   - older than MaxPriceAgeBlocks rejected (staleness);
//   - if a previous accepted observation exists: height regression rejected,
//     and a move larger than MaxPriceJumpBps of the previous price rejected.
//
// THESE CHECKS DO NOT PROVE THE PRICE IS TRUE OR THAT IT CAME FROM A TRUSTED
// SOURCE. Anyone able to submit a price can submit a fresh, non-zero, small
// step. With hasPrev == false there is no jump reference at all, so the first
// price of a market is accepted on faith by this function; a market creator's
// initial price must never be treated as authoritative.
func ValidatePrice(cfg RiskConfig, prev PriceObservation, hasPrev bool, next PriceObservation, nowHeight uint64) error {
	if next.Price == 0 {
		return ErrZeroPrice
	}
	if next.Height > nowHeight {
		return ErrFuturePriceHeight
	}
	if nowHeight-next.Height > cfg.MaxPriceAgeBlocks {
		return ErrStalePrice
	}
	if !hasPrev {
		return nil
	}
	if prev.Price == 0 {
		return ErrZeroPrice
	}
	if next.Height < prev.Height {
		return ErrPriceHeightRegression
	}
	// maxDelta rounds DOWN, so the allowed band is never wider than configured.
	maxDelta, err := MulDivDown(prev.Price, cfg.MaxPriceJumpBps, BpsScale)
	if err != nil {
		return err
	}
	var diff uint64
	if next.Price >= prev.Price {
		diff = next.Price - prev.Price
	} else {
		diff = prev.Price - next.Price
	}
	if diff > maxDelta {
		return ErrPriceJump
	}
	return nil
}

// ---------------------------------------------------------------------------
// Collateral valuation, health, borrowing power
// ---------------------------------------------------------------------------

// CollateralValue returns the value in ugnot of `amount` collateral base
// units at `price`. Rounds DOWN. ErrOverflow if the value exceeds uint64
// (far above the total GNOT supply in ugnot).
func CollateralValue(cfg RiskConfig, amount, price uint64) (uint64, error) {
	if price == 0 {
		return 0, ErrZeroPrice
	}
	unit, err := CollateralUnit(cfg.CollateralDecimals)
	if err != nil {
		return 0, err
	}
	return mulDivFull(amount, price, 1, unit, PriceScale, false)
}

// ValueToCollateralDown converts a ugnot value into collateral base units at
// `price`. Rounds DOWN.
func ValueToCollateralDown(cfg RiskConfig, value, price uint64) (uint64, error) {
	if price == 0 {
		return 0, ErrZeroPrice
	}
	unit, err := CollateralUnit(cfg.CollateralDecimals)
	if err != nil {
		return 0, err
	}
	return mulDivFull(value, unit, PriceScale, price, 1, false)
}

// MaxBorrowAssets returns the most ugnot a position with `collateral` may owe
// when borrowing: floor(value * LtvBps / BpsScale). Rounds DOWN.
func MaxBorrowAssets(cfg RiskConfig, collateral, price uint64) (uint64, error) {
	value, err := CollateralValue(cfg, collateral, price)
	if err != nil {
		return 0, err
	}
	return MulDivDown(value, cfg.LtvBps, BpsScale)
}

// MaxAdditionalBorrow returns how much more may be borrowed given the current
// debt (ugnot): max(0, MaxBorrowAssets - currentDebt).
func MaxAdditionalBorrow(cfg RiskConfig, collateral, price, currentDebt uint64) (uint64, error) {
	maxBorrow, err := MaxBorrowAssets(cfg, collateral, price)
	if err != nil {
		return 0, err
	}
	if currentDebt >= maxBorrow {
		return 0, nil
	}
	return maxBorrow - currentDebt, nil
}

// borrowPowerAtThreshold returns floor(value * LiquidationThresholdBps / BpsScale).
func borrowPowerAtThreshold(cfg RiskConfig, collateral, price uint64) (uint64, error) {
	value, err := CollateralValue(cfg, collateral, price)
	if err != nil {
		return 0, err
	}
	return MulDivDown(value, cfg.LiquidationThresholdBps, BpsScale)
}

// HealthFactor returns floor(borrowPowerAtThreshold * WadScale / debt) in Wad.
// A value below WadScale is exactly equivalent to "liquidatable" (see
// IsLiquidatable). Zero debt returns MaxHealthFactor; a quotient above uint64
// saturates to MaxHealthFactor (safe: it only happens for hugely over-
// collateralised positions).
func HealthFactor(cfg RiskConfig, collateral, debt, price uint64) (uint64, error) {
	if price == 0 {
		return 0, ErrZeroPrice
	}
	if debt == 0 {
		return MaxHealthFactor, nil
	}
	power, err := borrowPowerAtThreshold(cfg, collateral, price)
	if err != nil {
		return 0, err
	}
	hf, err := MulDivDown(power, WadScale, debt)
	if err == ErrOverflow {
		return MaxHealthFactor, nil
	}
	if err != nil {
		return 0, err
	}
	return hf, nil
}

// IsLiquidatable reports whether debt > floor(value * LiquidationThreshold).
// A position with zero debt is never liquidatable. The caller must pass a
// price that passed ValidatePrice and a debt that is current (after accrual).
func IsLiquidatable(cfg RiskConfig, collateral, debt, price uint64) (bool, error) {
	if price == 0 {
		return false, ErrZeroPrice
	}
	if debt == 0 {
		return false, nil
	}
	power, err := borrowPowerAtThreshold(cfg, collateral, price)
	if err != nil {
		return false, err
	}
	return debt > power, nil
}

// ---------------------------------------------------------------------------
// Liquidation
// ---------------------------------------------------------------------------

// MaxLiquidatableDebt returns the most debt a single liquidation may repay:
// floor(debt * CloseFactorBps / BpsScale), with a DUST RULE: if that would
// leave less than cfg.MinDebtAssets of debt (or round to zero), the whole debt
// may be repaid. This is the only case where the close factor is exceeded;
// without it dust debts could never be cleared.
func MaxLiquidatableDebt(cfg RiskConfig, debt uint64) (uint64, error) {
	maxRepay, err := MulDivDown(debt, CloseFactorBps, BpsScale)
	if err != nil {
		return 0, err
	}
	if maxRepay == 0 || debt-maxRepay < cfg.MinDebtAssets {
		return debt, nil
	}
	return maxRepay, nil
}

// CalcLiquidation computes a partial liquidation.
//
// Inputs: the borrower's collateral and CURRENT debt (ugnot), a validated
// price, and the repay amount the liquidator asks for.
//
// Rules:
//  1. Zero request / no debt / zero price are rejected.
//  2. The position must be liquidatable, else ErrPositionHealthy.
//  3. repay = min(requested, MaxLiquidatableDebt).
//  4. seize = collateral worth repay * (1 + bonus). Both conversions round
//     DOWN, so the borrower is never charged more than the bonus formula.
//  5. If seize would exceed the collateral, the liquidator takes ALL the
//     collateral and repay is reduced to floor(collateralValue / (1+bonus)),
//     so the liquidator never pays more than the collateral is worth. If that
//     is zero, ErrInsufficientCollateral.
//  6. If the seize amount rounds to zero collateral units the call is
//     rejected (ErrDustLiquidation, or ErrInsufficientCollateral when the
//     borrower has no collateral at all).
//  7. BadDebt is set when collateral is exhausted but debt remains. This
//     package only reports it; socialising or covering it is a later milestone.
//
// Bounds guaranteed on success: RepayAssets <= requestedRepay,
// RepayAssets <= MaxLiquidatableDebt(debt) <= debt, SeizeCollateral <=
// collateral.
func CalcLiquidation(cfg RiskConfig, collateral, debt, price, requestedRepay uint64) (LiquidationResult, error) {
	var res LiquidationResult
	if requestedRepay == 0 {
		return res, ErrZeroAmount
	}
	if debt == 0 {
		return res, ErrNoDebt
	}
	if price == 0 {
		return res, ErrZeroPrice
	}
	liq, err := IsLiquidatable(cfg, collateral, debt, price)
	if err != nil {
		return res, err
	}
	if !liq {
		return res, ErrPositionHealthy
	}
	maxRepay, err := MaxLiquidatableDebt(cfg, debt)
	if err != nil {
		return res, err
	}
	repay := requestedRepay
	if repay > maxRepay {
		repay = maxRepay
	}
	seizeValue, err := MulDivDown(repay, BpsScale+cfg.LiquidationBonusBps, BpsScale)
	if err != nil {
		return res, err
	}
	seize, err := ValueToCollateralDown(cfg, seizeValue, price)
	if err != nil {
		return res, err
	}
	if seize > collateral {
		collValue, err := CollateralValue(cfg, collateral, price)
		if err != nil {
			return res, err
		}
		capRepay, err := MulDivDown(collValue, BpsScale, BpsScale+cfg.LiquidationBonusBps)
		if err != nil {
			return res, err
		}
		if capRepay == 0 {
			return res, ErrInsufficientCollateral
		}
		if capRepay < repay {
			repay = capRepay
		}
		seize = collateral
	}
	if seize == 0 {
		// Never let a liquidator pay debt and receive nothing.
		if collateral == 0 {
			return res, ErrInsufficientCollateral
		}
		return res, ErrDustLiquidation
	}
	res.RepayAssets = repay
	res.SeizeCollateral = seize
	res.RemainingDebt = debt - repay
	res.RemainingCollateral = collateral - seize
	if res.RemainingCollateral == 0 && res.RemainingDebt > 0 {
		res.BadDebt = res.RemainingDebt
	}
	return res, nil
}
