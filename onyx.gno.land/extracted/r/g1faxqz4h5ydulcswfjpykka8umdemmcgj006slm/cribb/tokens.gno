package cribb

// MILESTONE 02 - UNAUDITED. NOT PRODUCTION READY.

// NativeDenom is the only coin denomination the realm accepts or pays.
const NativeDenom = "ugnot"

// Error is a constant string error type (no imports needed).
type Error string

func (e Error) Error() string { return string(e) }

const (
	ErrNotAdmin               Error = "cribb: caller is not the administrator"
	ErrNotPendingAdmin        Error = "cribb: caller is not the pending administrator"
	ErrNotReporter            Error = "cribb: caller is not an authorized price reporter"
	ErrReporterExists         Error = "cribb: reporter already registered"
	ErrReporterLimit          Error = "cribb: reporter limit reached"
	ErrUnknownMarket          Error = "cribb: unknown market"
	ErrDuplicateMarket        Error = "cribb: a market for this collateral token already exists"
	ErrInvalidQuorum          Error = "cribb: invalid oracle quorum"
	ErrTokenRegistryUnverified Error = "cribb: GRC20 registry adapter is not verified/implemented"
	ErrTokenNotRegistered     Error = "cribb: collateral token not registered"
	ErrTokenDecimals          Error = "cribb: token decimals do not match market config"
	ErrTokenDeltaMismatch     Error = "cribb: token balance change does not equal requested amount"
	ErrTokenTransferFailed    Error = "cribb: token transfer failed"
	ErrNativeSendFailed       Error = "cribb: native coin transfer failed"
	ErrMarketPaused           Error = "cribb: market is paused"
	ErrMarketImpaired         Error = "cribb: market carries unabsorbed bad debt"
	ErrOracleUnavailable      Error = "cribb: no valid oracle price (uninitialised, tripped or paused)"
	ErrOracleStale            Error = "cribb: oracle price is stale"
	ErrOracleQuorum           Error = "cribb: insufficient fresh oracle quorum"
	ErrNotTripped             Error = "cribb: oracle circuit breaker is not tripped"
	ErrReentrant              Error = "cribb: reentrant call"
	ErrSlippage               Error = "cribb: slippage limit violated"
	ErrZeroAmount             Error = "cribb: zero amount"
	ErrInsufficientLiquidity  Error = "cribb: insufficient market liquidity"
	ErrInsufficientShares     Error = "cribb: insufficient shares"
	ErrInsufficientCollateral Error = "cribb: insufficient collateral"
	ErrExceedsBorrowCapacity  Error = "cribb: borrow exceeds collateral capacity"
	ErrUnhealthyAfterWithdraw Error = "cribb: position would be unhealthy after withdrawal"
	ErrNoDebt                 Error = "cribb: position has no debt"
	ErrDebtDust               Error = "cribb: repayment would leave debt dust"
	ErrDebtBelowMin           Error = "cribb: resulting debt below the market minimum"
	ErrSolvency               Error = "cribb: realm native balance does not back accounted cash"
	ErrCollateralInsolvent    Error = "cribb: realm token balance does not back accounted collateral"
	ErrInvariant              Error = "cribb: accounting invariant violated"
	ErrBadAmount              Error = "cribb: amount out of range"
)

// NativeBank abstracts the realm's native ugnot account. The chain adapter
// (actions.gno) implements it with chain/banker. Tests use a fake.
type NativeBank interface {
	// Balance is the realm's CURRENT ugnot balance (including any coins
	// attached to the executing transaction, which are credited before the
	// call runs).
	Balance() uint64
	// Send pays ugnot from the realm to `to`. It must return an error (or
	// the chain adapter panics) if the payment cannot be made.
	Send(to address, amt uint64) error
}

// CollateralToken abstracts a GRC20-like collateral token. The production
// adapter for the real Onyx GRC20 registry is NOT implemented (Stage A only
// prepared the per-call resolver plumbing). See SECURITY_NOTES.md and
// BUILD_STATUS.md.
type CollateralToken interface {
	Decimals() uint8
	BalanceOf(addr address) uint64
	// TransferFrom moves `amount` from `from` to `to` using an allowance that
	// `from` previously granted to the realm.
	TransferFrom(from, to address, amount uint64) error
	// Transfer moves `amount` from the realm's own balance to `to`.
	Transfer(to address, amount uint64) error
}

// TokenResolver isolates registry lookup from the accounting engine. The
// production resolver deliberately fails closed until a real Onyx adapter has
// been independently verified and installed.
//
// A TokenResolver is PER CALL: every exported entry point obtains one from
// productionResolver(cur) (actions.gno) and hands it to the engine through
// Env.Tokens. There is no package-level resolver or resolver factory variable.
// A realm value cannot be persisted (the VM aborts with "cannot persist realm
// value"), so a future adapter that needs `cur` MUST be constructed per call.
// Tests supply fakes only by passing them explicitly to the unexported *With
// entry point bodies or by setting Env.Tokens on an Env they build themselves.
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
