package cribb

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"

	pcribb "gno.land/p/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"
)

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

func productionResolver(cur realm) TokenResolver {
	return newGRC20Resolver(cur)
}

func mustEnv(cur realm, withBank bool) Env {
	return newEnv(cur, withBank, productionResolver(cur))
}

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

func mustUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("cribb: payable functions must be called directly by a user (maketx call)")
	}
}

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

func CreateMarket(cur realm, collateralTokenPath string, cfg pcribb.RiskConfig, minOracleQuorum uint64) uint64 {
	return createMarketWith(cur, productionResolver(cur), collateralTokenPath, cfg, minOracleQuorum)
}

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

func DepositCollateral(cur realm, marketID uint64, amount uint64) {
	depositCollateralWith(cur, productionResolver(cur), marketID, amount)
}

func depositCollateralWith(cur realm, tokens TokenResolver, marketID uint64, amount uint64) {
	mustNoAttached()
	env := newEnv(cur, false, tokens)
	check(eng.depositCollateral(env, marketID, amount))
}

func WithdrawCollateral(cur realm, marketID uint64, amount uint64) {
	withdrawCollateralWith(cur, productionResolver(cur), marketID, amount)
}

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