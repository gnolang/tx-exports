package cribb

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"

	pcribb "gno.land/p/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"
)

// MILESTONE 02 - UNAUDITED. NOT PRODUCTION READY.
//
// This file is the ONLY place that touches chain/banker, chain/runtime and the
// crossing-function capability. It compiles and runs on Gno v1.8.0 and is
// exercised by actions_test.gno and the filetests (see BUILD_STATUS.md for what
// is and is not covered). Every entry point panics on any error so that the VM
// reverts the transaction, including coins attached to it.
//
// PAYMENT SAFETY. unsafe.OriginSend() reports the coins attached to the ORIGINAL
// transaction, not the coins this realm actually received. If any code realm
// (an intermediary, or the ephemeral realm of `maketx run`) sits between the
// user and this realm, it can consume that envelope and still call us, so the
// reported amount would be fictitious. Payable entry points therefore require
// cur.Previous().IsUserCall() (a direct `maketx call` from an EOA) BEFORE they
// read OriginSend. IsUser() is deliberately NOT used: it also accepts the
// ephemeral `maketx run` realm. Non-payable entry points only REJECT attached
// coins (so nothing is stranded); they need no caller restriction.

const maxInt64 uint64 = 9_223_372_036_854_775_807

// chainBank implements NativeBank with chain/banker. Method values are stored
// so the banker's concrete type never needs to be named.
type chainBank struct {
	self address
	b    banker.Banker
}

func (c *chainBank) Balance() uint64 {
	v := c.b.GetCoin(c.self, NativeDenom)
	if v < 0 {
		return 0
	}
	return uint64(v)
}

func (c *chainBank) Send(to address, amt uint64) error {
	if amt == 0 || amt > maxInt64 {
		return ErrBadAmount
	}
	c.b.SendCoins(c.self, to, chain.Coins{chain.Coin{Denom: NativeDenom, Amount: int64(amt)}})
	return nil
}

// productionResolver returns the TokenResolver used by every production entry
// point. It is a plain function, not a variable: there is no package-level
// resolver or factory that anything could reassign. It is called once per entry
// point call, so a Stage B adapter that must capture the live realm capability
// (`cur`) is built per call and lives only for that call; nothing realm-bound
// is ever stored in package state (the VM rejects it anyway: "cannot persist
// realm value").
//
// Stage B: returns the GRC20 registry adapter (grc20_adapter.gno), built per
// call around the live `cur`. A nil Env.Tokens still fails closed (tokens.gno).
func productionResolver(cur realm) TokenResolver {
	return newGRC20Resolver(cur)
}

// mustEnv builds the per-call Env for entry points that never resolve a token.
// It always carries the production resolver, so even a future change that made
// one of them touch a token could only fail closed.
func mustEnv(cur realm, withBank bool) Env {
	return newEnv(cur, withBank, productionResolver(cur))
}

// newEnv builds the per-call Env with an EXPLICIT resolver. It is reached only
// from mustEnv (production resolver) and from the four unexported *With entry
// point bodies below, which receive their resolver from the exported entry
// point (production) or from a test. Other realms cannot call unexported
// functions.
func newEnv(cur realm, withBank bool, tokens TokenResolver) Env {
	if !cur.IsCurrent() {
		panic("cribb: invalid realm capability")
	}
	env := Env{
		Caller: cur.Previous().Address(),
		Self:   cur.Address(),
		Height: uint64(runtime.ChainHeight()),
		Tokens: tokens,
	}
	if withBank {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		env.Bank = &chainBank{self: env.Self, b: b}
	}
	return env
}

// mustUserCall requires that the immediate caller is an EOA making a direct
// call. See the PAYMENT SAFETY note at the top of this file.
func mustUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("cribb: payable functions must be called directly by a user (maketx call)")
	}
}

// mustAttachedUgnot returns the attached ugnot amount. The caller must be a
// direct user call (checked first, before OriginSend is read). Exactly one coin
// of denomination ugnot and a positive amount are required.
func mustAttachedUgnot(cur realm) uint64 {
	mustUserCall(cur)
	coins := unsafe.OriginSend()
	if len(coins) != 1 {
		panic("cribb: exactly one coin (ugnot) must be attached")
	}
	if coins[0].Denom != NativeDenom || coins[0].Amount <= 0 {
		panic("cribb: only a positive ugnot amount may be attached")
	}
	return uint64(coins[0].Amount)
}

// mustNoAttached rejects accidental payments to functions that take none
// (they would otherwise be stranded in the realm).
func mustNoAttached() {
	if len(unsafe.OriginSend()) != 0 {
		panic("cribb: this function does not accept coins")
	}
}

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// ---- Markets and oracle ----

func CreateMarket(cur realm, collateralTokenPath string, cfg pcribb.RiskConfig, minOracleQuorum uint64) uint64 {
	return createMarketWith(cur, productionResolver(cur), collateralTokenPath, cfg, minOracleQuorum)
}

// createMarketWith is the whole body of CreateMarket with the resolver passed
// explicitly. The exported entry point always passes productionResolver(cur);
// tests pass a fake. All guards (mustNoAttached, Env construction) live here,
// so a test drives exactly the production code path.
func createMarketWith(cur realm, tokens TokenResolver, collateralTokenPath string, cfg pcribb.RiskConfig, minOracleQuorum uint64) uint64 {
	mustNoAttached()
	env := newEnv(cur, false, tokens)
	id, err := eng.createMarket(env, collateralTokenPath, cfg, minOracleQuorum)
	check(err)
	return id
}

func SubmitPrice(cur realm, marketID uint64, price uint64) {
	mustNoAttached()
	env := mustEnv(cur, false)
	_, err := eng.submitPrice(env, marketID, price)
	check(err)
}

// ---- Lenders ----

func Supply(cur realm, marketID uint64, minShares uint64) uint64 {
	attached := mustAttachedUgnot(cur)
	env := mustEnv(cur, true)
	shares, err := eng.supply(env, marketID, attached, minShares)
	check(err)
	return shares
}

func Withdraw(cur realm, marketID uint64, assets uint64, maxShares uint64) uint64 {
	mustNoAttached()
	env := mustEnv(cur, true)
	shares, err := eng.withdraw(env, marketID, assets, maxShares)
	check(err)
	return shares
}

// ---- Borrowers ----

func DepositCollateral(cur realm, marketID uint64, amount uint64) {
	depositCollateralWith(cur, productionResolver(cur), marketID, amount)
}

// depositCollateralWith: see createMarketWith.
func depositCollateralWith(cur realm, tokens TokenResolver, marketID uint64, amount uint64) {
	mustNoAttached()
	env := newEnv(cur, false, tokens)
	check(eng.depositCollateral(env, marketID, amount))
}

func WithdrawCollateral(cur realm, marketID uint64, amount uint64) {
	withdrawCollateralWith(cur, productionResolver(cur), marketID, amount)
}

// withdrawCollateralWith: see createMarketWith.
func withdrawCollateralWith(cur realm, tokens TokenResolver, marketID uint64, amount uint64) {
	mustNoAttached()
	env := newEnv(cur, false, tokens)
	check(eng.withdrawCollateral(env, marketID, amount))
}

func Borrow(cur realm, marketID uint64, amount uint64, maxDebtShares uint64) uint64 {
	mustNoAttached()
	env := mustEnv(cur, true)
	shares, err := eng.borrow(env, marketID, amount, maxDebtShares)
	check(err)
	return shares
}

func Repay(cur realm, marketID uint64) uint64 {
	attached := mustAttachedUgnot(cur)
	env := mustEnv(cur, true)
	applied, err := eng.repay(env, marketID, attached)
	check(err)
	return applied
}

// Liquidate repays up to the attached ugnot of the borrower's debt. It returns
// (ugnot repaid, collateral base units received).
func Liquidate(cur realm, marketID uint64, borrower address, minCollateralOut uint64) (uint64, uint64) {
	return liquidateWith(cur, productionResolver(cur), marketID, borrower, minCollateralOut)
}

// liquidateWith: see createMarketWith.
func liquidateWith(cur realm, tokens TokenResolver, marketID uint64, borrower address, minCollateralOut uint64) (uint64, uint64) {
	attached := mustAttachedUgnot(cur)
	env := newEnv(cur, true, tokens)
	repaid, seized, err := eng.liquidate(env, marketID, borrower, attached, minCollateralOut)
	check(err)
	return repaid, seized
}

// ---- Administrator ----

func AddReporter(cur realm, reporter address) {
	mustNoAttached()
	check(eng.addReporter(mustEnv(cur, false), reporter))
}

func RemoveReporter(cur realm, reporter address) {
	mustNoAttached()
	check(eng.removeReporter(mustEnv(cur, false), reporter))
}

func PauseMarket(cur realm, marketID uint64) {
	mustNoAttached()
	check(eng.setPaused(mustEnv(cur, false), marketID, true))
}

func UnpauseMarket(cur realm, marketID uint64) {
	mustNoAttached()
	check(eng.setPaused(mustEnv(cur, false), marketID, false))
}

// RecoverOracle re-baselines a market whose price circuit breaker tripped, using
// the median of the CURRENT fresh quorum (the administrator supplies no price).
func RecoverOracle(cur realm, marketID uint64) {
	mustNoAttached()
	check(eng.recoverOracle(mustEnv(cur, false), marketID))
}

func ProposeAdmin(cur realm, next address) {
	mustNoAttached()
	check(eng.proposeAdmin(mustEnv(cur, false), next))
}

func AcceptAdmin(cur realm) {
	mustNoAttached()
	check(eng.acceptAdmin(mustEnv(cur, false)))
}

