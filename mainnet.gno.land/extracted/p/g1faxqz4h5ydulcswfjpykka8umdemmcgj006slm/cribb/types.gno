package cribb

const (
	BpsScale uint64 = 10_000
	WadScale uint64 = 1_000_000_000_000_000_000
	PriceScale uint64 = 1_000_000
	VirtualUnits uint64 = 1_000_000
	MaxLtvBps uint64 = 8_500
	MaxLiquidationBonusBps uint64 = 1_500
	CloseFactorBps uint64 = 5_000
	BlocksPerYear uint64 = 6_307_200
)

const (
	VirtualShares uint64 = VirtualUnits
	VirtualAssets uint64 = 1
	MaxUint64 uint64 = 18_446_744_073_709_551_615
	BpsToWad uint64 = 100_000_000_000_000
	MaxBorrowRateBps uint64 = 100_000
	MaxReserveFactorBps uint64 = 5_000
	MaxCollateralDecimals uint8 = 18
	MaxAccrualBlocks uint64 = BlocksPerYear
	MaxAccrualChunks uint64 = 20
	MaxHealthFactor uint64 = MaxUint64
)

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

type RiskConfig struct {
	LtvBps uint64
	LiquidationThresholdBps uint64
	LiquidationBonusBps uint64
	BaseRateBps  uint64
	SlopeLowBps  uint64
	SlopeHighBps uint64
	KinkBps uint64
	ReserveFactorBps uint64
	CollateralDecimals uint8
	MaxPriceAgeBlocks uint64
	MaxPriceJumpBps uint64
	MinDebtAssets uint64
}

type Market struct {
	Config RiskConfig
	TotalSupplyAssets uint64
	TotalSupplyShares uint64
	TotalBorrowAssets uint64
	TotalBorrowShares uint64
	TotalReserves uint64
	LastAccrualHeight uint64
}

// Position is one account's state in one market.
type Position struct {
	SupplyShares uint64
	BorrowShares uint64
	CollateralAmount uint64 
}

type PriceObservation struct {
	Price  uint64
	Height uint64
}

// LiquidationResult is the outcome of CalcLiquidation.
type LiquidationResult struct {
	RepayAssets uint64 
	SeizeCollateral uint64 
	RemainingDebt uint64
	RemainingCollateral uint64
	BadDebt uint64 
}