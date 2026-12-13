package cribb

// NativeDenom is the only coin denomination the realm accepts or pays.
const NativeDenom = "ugnot"

// Error is a constant string error type (no imports needed).
type Error string

func (e Error) Error() string { return string(e) }

const (
	ErrNotAdmin Error = "cribb: caller is not the administrator"
	ErrNotPendingAdmin Error = "cribb: caller is not the pending administrator"
	ErrNotReporter Error = "cribb: caller is not an authorized price reporter"
	ErrReporterExists Error = "cribb: reporter already registered"
	ErrReporterLimit Error = "cribb: reporter limit reached"
	ErrUnknownMarket Error = "cribb: unknown market"
	ErrDuplicateMarket Error = "cribb: a market for this collateral token already exists"
	ErrInvalidQuorum Error = "cribb: invalid oracle quorum"
	ErrTokenRegistryUnverified Error = "cribb: GRC20 registry adapter is not verified/implemented"
	ErrTokenNotRegistered Error = "cribb: collateral token not registered"
	ErrTokenDecimals Error = "cribb: token decimals do not match market config"
	ErrTokenDeltaMismatch Error = "cribb: token balance change does not equal requested amount"
	ErrTokenTransferFailed Error = "cribb: token transfer failed"
	ErrNativeSendFailed Error = "cribb: native coin transfer failed"
	ErrMarketPaused Error = "cribb: market is paused"
	ErrMarketImpaired Error = "cribb: market carries unabsorbed bad debt"
	ErrOracleUnavailable Error = "cribb: no valid oracle price (uninitialised, tripped or paused)"
	ErrOracleStale Error = "cribb: oracle price is stale"
	ErrOracleQuorum Error = "cribb: insufficient fresh oracle quorum"
	ErrNotTripped Error = "cribb: oracle circuit breaker is not tripped"
	ErrReentrant Error = "cribb: reentrant call"
	ErrSlippage Error = "cribb: slippage limit violated"
	ErrZeroAmount Error = "cribb: zero amount"
	ErrInsufficientLiquidity  Error = "cribb: insufficient market liquidity"
	ErrInsufficientShares     Error = "cribb: insufficient shares"
	ErrInsufficientCollateral Error = "cribb: insufficient collateral"
	ErrExceedsBorrowCapacity  Error = "cribb: borrow exceeds collateral capacity"
	ErrUnhealthyAfterWithdraw Error = "cribb: position would be unhealthy after withdrawal"
	ErrNoDebt Error = "cribb: position has no debt"
	ErrDebtDust Error = "cribb: repayment would leave debt dust"
	ErrDebtBelowMin Error = "cribb: resulting debt below the market minimum"
	ErrSolvency Error = "cribb: realm native balance does not back accounted cash"
	ErrCollateralInsolvent    Error = "cribb: realm token balance does not back accounted collateral"
	ErrInvariant Error = "cribb: accounting invariant violated"
	ErrBadAmount Error = "cribb: amount out of range"
)

// NativeBank abstracts the realm's native ugnot account. The chain adapter
// (actions.gno) implements it with chain/banker. Tests use a fake.
type NativeBank interface {
	Balance() uint64
	Send(to address, amt uint64) error
}

type CollateralToken interface {
	Decimals() uint8
	BalanceOf(addr address) uint64
	TransferFrom(from, to address, amount uint64) error
	Transfer(to address, amount uint64) error
}

type TokenResolver interface {
	Resolve(path string) (CollateralToken, error)
}

type unverifiedTokenResolver struct{}

func (unverifiedTokenResolver) Resolve(path string) (CollateralToken, error) {
	return nil, ErrTokenRegistryUnverified
}

// resolver returns the per-call resolver, failing closed when the Env carries
// none (a zero-value Env must never resolve a token).
func (env Env) resolver() TokenResolver {
	if env.Tokens == nil {
		return unverifiedTokenResolver{}
	}
	return env.Tokens
}