package cribb

// This file uses no imports and only core language features (integers,
// structs, loops). It deliberately avoids math/bits, math/big and
// math/overflow so that it does not depend on which of those exist in a given
// Gno release.


// 192-bit helpers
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
		carry := r >> 63
		r = (r << 1) | bitAt(n, i)
		if carry == 1 || r >= d {
			r -= d 
			q = setBit(q, i)
		}
	}
	return q, r
}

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

func ValidateRiskConfig(cfg RiskConfig) error {
	if cfg.LtvBps == 0 || cfg.LtvBps > MaxLtvBps {
		return ErrInvalidLtv
	}

	if cfg.LiquidationThresholdBps <= cfg.LtvBps || cfg.LiquidationThresholdBps > BpsScale {
		return ErrInvalidThreshold
	}
	if cfg.LiquidationBonusBps == 0 || cfg.LiquidationBonusBps > MaxLiquidationBonusBps {
		return ErrInvalidBonus
	}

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


func AvailableLiquidity(m Market) uint64 {
	if m.TotalBorrowAssets >= m.TotalSupplyAssets {
		return 0
	}
	return m.TotalSupplyAssets - m.TotalBorrowAssets
}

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
	lenderInterest := interest - fee 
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

func AssetsForSupplyShares(m Market, shares uint64) (uint64, error) {
	return ConvertToAssetsDown(shares, m.TotalSupplyAssets, m.TotalSupplyShares)
}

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