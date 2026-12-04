// Package cribb is the pure (stateless) math and type foundation of
// Cribb Finance, an isolated lending protocol for native GNOT on Gno.land.
//
// MILESTONE 01 - UNAUDITED. NOT PRODUCTION READY.
//
// Conventions used everywhere in this package:
//
//   - All amounts are uint64. GNOT amounts are in ugnot (1 GNOT = 1_000_000
//     ugnot). Collateral amounts are in the collateral token's base units.
//   - Every function is pure: it takes values and returns values. Nothing
//     here reads chain state, a caller, a coin balance or a GRC20 token.
//   - Every fallible function returns an error. Nothing panics.
//   - Intermediate products are computed in up to 192 bits, so a result is
//     only rejected (ErrOverflow) if the FINAL result does not fit in uint64.
//   - Rounding direction is stated in each function's comment. The rule is:
//     round in the direction that protects the protocol (debt and required
//     collateral round up; credited balances, borrowing power and seized
//     value round down).
//
// Price convention: Price is the value of ONE WHOLE collateral token in ugnot,
// multiplied by PriceScale. For example a token worth 2 GNOT has
// Price = 2 * 1_000_000 * PriceScale = 2_000_000_000_000. The value of
// `amount` base units in ugnot is
//
//	amount * Price / (10^CollateralDecimals * PriceScale)
package cribb

const (
	// BpsScale is 100% expressed in basis points.
	BpsScale uint64 = 10_000
	// WadScale is 1.0 in 18-decimal fixed point (rates, utilization,
	// health factor).
	WadScale uint64 = 1_000_000_000_000_000_000
	// PriceScale is the fixed-point scale of Price (see package comment).
	PriceScale uint64 = 1_000_000
	// VirtualUnits is the virtual share offset used against share
	// inflation / donation attacks.
	VirtualUnits uint64 = 1_000_000
	// MaxLtvBps is the hard ceiling for RiskConfig.LtvBps (85%).
	MaxLtvBps uint64 = 8_500
	// MaxLiquidationBonusBps is the hard ceiling for the liquidation bonus (15%).
	MaxLiquidationBonusBps uint64 = 1_500
	// CloseFactorBps is the maximum share of a position's debt that one
	// liquidation may repay (50%), subject to the dust rule in
	// MaxLiquidatableDebt.
	CloseFactorBps uint64 = 5_000
	// BlocksPerYear converts annual rates to per-block rates. It is a
	// configured constant, NOT a measured block time (see SECURITY_NOTES).
	BlocksPerYear uint64 = 6_307_200
)

// Constants added beyond the Milestone 01 specification. Each exists to make a
// specified requirement enforceable.
const (
	// VirtualShares is the virtual share offset (equals VirtualUnits).
	VirtualShares uint64 = VirtualUnits
	// VirtualAssets is the virtual asset offset. Pool conversions use
	// (totalAssets + VirtualAssets) and (totalShares + VirtualShares).
	VirtualAssets uint64 = 1

	// MaxUint64 is the largest uint64 (declared as a literal so the package
	// needs no imports).
	MaxUint64 uint64 = 18_446_744_073_709_551_615

	// BpsToWad converts a basis-point value to Wad (WadScale / BpsScale).
	BpsToWad uint64 = 100_000_000_000_000

	// MaxBorrowRateBps bounds every annual rate parameter and the maximum
	// reachable borrow rate (1_000%/year). It keeps rate math inside uint64.
	MaxBorrowRateBps uint64 = 100_000
	// MaxReserveFactorBps bounds the share of interest routed to reserves (50%).
	MaxReserveFactorBps uint64 = 5_000
	// MaxCollateralDecimals bounds RiskConfig.CollateralDecimals so that
	// 10^decimals fits in uint64.
	MaxCollateralDecimals uint8 = 18

	// MaxAccrualBlocks is the largest block interval accrued in one step.
	MaxAccrualBlocks uint64 = BlocksPerYear
	// MaxAccrualChunks is the maximum number of MaxAccrualBlocks-sized steps
	// a single AccrueInterest call will process (about 20 years).
	MaxAccrualChunks uint64 = 20

	// MaxHealthFactor is returned for positions with no debt, and used to
	// saturate health factors that exceed uint64.
	MaxHealthFactor uint64 = MaxUint64
)

// Error is a constant string error type. It needs no imports and is
// comparable, so callers can test `err == cribb.ErrOverflow`.
type Error string

// Error implements the error interface.
func (e Error) Error() string { return string(e) }

const (
	ErrOverflow              Error = "cribb: arithmetic overflow"
	ErrUnderflow             Error = "cribb: arithmetic underflow"
	ErrDivisionByZero        Error = "cribb: division by zero"
	ErrZeroAmount            Error = "cribb: zero amount"
	ErrZeroShares            Error = "cribb: operation would mint or burn zero shares"
	ErrZeroPrice             Error = "cribb: zero price"
	ErrStalePrice            Error = "cribb: stale price"
	ErrFuturePriceHeight     Error = "cribb: price height is in the future"
	ErrPriceHeightRegression Error = "cribb: price height older than previous observation"
	ErrPriceJump             Error = "cribb: price moved more than the allowed jump"
	ErrHeightRegression      Error = "cribb: block height regressed"
	ErrAccrualTooLong        Error = "cribb: accrual interval too long"
	ErrInvalidUtilization    Error = "cribb: utilization above 100%"
	ErrInvalidLtv            Error = "cribb: invalid LTV"
	ErrInvalidThreshold      Error = "cribb: invalid liquidation threshold"
	ErrInvalidBonus          Error = "cribb: invalid liquidation bonus"
	ErrLiquidationUnsafe     Error = "cribb: threshold plus bonus leaves no collateral cover"
	ErrInvalidKink           Error = "cribb: invalid kink"
	ErrInvalidRate           Error = "cribb: invalid rate parameters"
	ErrInvalidReserveFactor  Error = "cribb: invalid reserve factor"
	ErrInvalidDecimals       Error = "cribb: invalid collateral decimals"
	ErrInvalidOracleParams   Error = "cribb: invalid oracle parameters"
	ErrInvalidMinDebt        Error = "cribb: invalid minimum debt"
	ErrNoDebt                Error = "cribb: position has no debt"
	ErrPositionHealthy       Error = "cribb: position is not liquidatable"
	ErrInsufficientCollateral Error = "cribb: collateral too small to liquidate"
	ErrDustLiquidation       Error = "cribb: repay amount too small to seize any collateral"
)

// RiskConfig holds the per-market risk parameters. Every market has its own
// RiskConfig; there is no global risk state. Call ValidateRiskConfig before
// creating a market.
type RiskConfig struct {
	// LtvBps is the maximum loan-to-value allowed when OPENING or increasing
	// a borrow (<= MaxLtvBps).
	LtvBps uint64
	// LiquidationThresholdBps is the LTV above which a position becomes
	// liquidatable. Must be strictly greater than LtvBps.
	LiquidationThresholdBps uint64
	// LiquidationBonusBps is the extra collateral value a liquidator
	// receives (<= MaxLiquidationBonusBps).
	LiquidationBonusBps uint64

	// Kinked borrow rate, annual, in basis points:
	//   utilization 0       -> BaseRateBps
	//   utilization KinkBps -> BaseRateBps + SlopeLowBps
	//   utilization 100%    -> BaseRateBps + SlopeLowBps + SlopeHighBps
	BaseRateBps  uint64
	SlopeLowBps  uint64
	SlopeHighBps uint64
	// KinkBps is the utilization kink, in (0, BpsScale).
	KinkBps uint64

	// ReserveFactorBps is the share of accrued interest routed to protocol
	// reserves instead of lenders (<= MaxReserveFactorBps).
	ReserveFactorBps uint64

	// CollateralDecimals is the decimals of the collateral token (<= 18).
	CollateralDecimals uint8

	// MaxPriceAgeBlocks is how old (in blocks) a price may be.
	MaxPriceAgeBlocks uint64
	// MaxPriceJumpBps is the largest allowed move versus the previous
	// accepted price, in basis points of the previous price (<= BpsScale).
	MaxPriceJumpBps uint64

	// MinDebtAssets (ugnot, >= 1) is the dust threshold used by the
	// liquidation dust rule.
	MinDebtAssets uint64
}

// Market is the accounting state of ONE isolated collateral market. Markets
// share nothing; every function takes a single Market by value.
//
// Accounting identity maintained by AccrueInterest:
//
//	growth(TotalBorrowAssets) == growth(TotalSupplyAssets) + growth(TotalReserves)
//
// Cash backing the market is (TotalSupplyAssets - TotalBorrowAssets +
// TotalReserves) when the market has no bad debt; AvailableLiquidity excludes
// reserves.
type Market struct {
	Config            RiskConfig
	TotalSupplyAssets uint64 // ugnot owed to lenders, including accrued lender interest
	TotalSupplyShares uint64
	TotalBorrowAssets uint64 // ugnot owed by borrowers, including accrued interest
	TotalBorrowShares uint64
	TotalReserves     uint64 // ugnot of accrued protocol fees (not lendable)
	LastAccrualHeight uint64
}

// Position is one account's state in one market.
type Position struct {
	SupplyShares     uint64
	BorrowShares     uint64
	CollateralAmount uint64 // collateral token base units
}

// PriceObservation is a price together with the block height it refers to.
// Nothing in this package authenticates where a PriceObservation came from.
type PriceObservation struct {
	Price  uint64
	Height uint64
}

// LiquidationResult is the outcome of CalcLiquidation.
type LiquidationResult struct {
	RepayAssets         uint64 // ugnot the liquidator repays
	SeizeCollateral     uint64 // collateral base units the liquidator receives
	RemainingDebt       uint64 // borrower debt after liquidation (ugnot)
	RemainingCollateral uint64 // borrower collateral after liquidation
	BadDebt             uint64 // RemainingDebt if collateral is exhausted, else 0
}
