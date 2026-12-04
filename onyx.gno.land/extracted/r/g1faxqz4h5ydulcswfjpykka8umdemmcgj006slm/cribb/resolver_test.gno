package cribb

import (
	"testing"
)

// Stage A tests: per-call TokenResolver plumbing. None of these prove real
// GRC20/Onyx compatibility or on-chain transaction rollback; they prove that
// the engine only ever resolves tokens through the Env of the current call and
// that every missing/unverified resolver fails closed.

// A zero-value Env (no resolver) must never resolve a token.
func TestMissingResolverFailsClosedOnCreateMarket(t *testing.T) {
	w := newWorld()
	env := w.env(tCreator)
	env.Tokens = nil
	next := w.e.nextMarketID
	audit := w.e.audit.Size()

	_, err := w.e.createMarket(env, pathA, tCfg(), 1)
	wantErr(t, "nil Env.Tokens", err, ErrTokenRegistryUnverified)
	wantTrue(t, "lock released", !w.e.locked)
	wantTrue(t, "no market allocated", w.e.nextMarketID == next)
	_, indexed := avlGet(w.e.tokenIndex, pathA)
	wantTrue(t, "token not indexed", !indexed)
	wantTrue(t, "no audit entry", w.e.audit.Size() == audit)
}

// A market created with a working resolver must still fail closed on every
// token-touching operation when a later call carries no resolver, and no
// token balance may move.
func TestMissingResolverFailsClosedOnTokenOperations(t *testing.T) {
	w := newWorld()
	id := w.openMarket(pathA, tCfg())
	w.deposit(pathA, id, tBorrow, 1_000)
	tok := w.toks[pathA]
	userBal, realmBal := tok.BalanceOf(tBorrow), tok.BalanceOf(tSelf)
	audit := w.e.audit.Size()

	noTok := func(c address) Env {
		env := w.env(c)
		env.Tokens = nil
		return env
	}

	w.fundToken(pathA, tBorrow, 500)
	userBal = tok.BalanceOf(tBorrow)
	err := w.e.depositCollateral(noTok(tBorrow), id, 500)
	wantErr(t, "deposit without resolver", err, ErrTokenRegistryUnverified)

	err = w.e.withdrawCollateral(noTok(tBorrow), id, 100)
	wantErr(t, "withdraw without resolver", err, ErrTokenRegistryUnverified)

	_, _, err = w.e.liquidate(noTok(tLiq), id, tBorrow, 1, 0)
	wantErr(t, "liquidate without resolver", err, ErrTokenRegistryUnverified)

	wantTrue(t, "lock released", !w.e.locked)
	wantTrue(t, "user token balance unchanged", tok.BalanceOf(tBorrow) == userBal)
	wantTrue(t, "realm token balance unchanged", tok.BalanceOf(tSelf) == realmBal)
	wantTrue(t, "no audit entries", w.e.audit.Size() == audit)

	// Sanity: the same operations succeed with a resolver, so the failures
	// above are caused by the missing resolver and nothing else.
	wantTrue(t, "deposit works with resolver", w.e.depositCollateral(w.env(tBorrow), id, 500) == nil)
}

// The resolver comes only from the Env of the call: two independent worlds
// coexist, each seeing only its own tokens. With the old package-level
// resolver the world created last would have overwritten the first.
func TestResolverIsPerEnvNotGlobal(t *testing.T) {
	const onlyInOne = "gno.land/r/test/only-in-world-one"
	w1 := newWorld()
	w1.toks[onlyInOne] = newFakeToken(6)
	w1.toks[onlyInOne].world = w1
	w2 := newWorld() // created after w1; must not hijack w1's resolution

	_, err := w1.e.createMarket(w1.env(tCreator), onlyInOne, tCfg(), 1)
	wantTrue(t, "world one resolves its own token", err == nil)

	_, err = w2.e.createMarket(w2.env(tCreator), onlyInOne, tCfg(), 1)
	wantErr(t, "world two does not see world one's token", err, ErrTokenNotRegistered)
}

// A resolver is consulted through Env each time; swapping the Env resolver
// between two calls on the same engine changes the outcome of the second call.
func TestEnvResolverIsConsultedPerCall(t *testing.T) {
	w := newWorld()

	env := w.env(tCreator)
	env.Tokens = unverifiedTokenResolver{}
	_, err := w.e.createMarket(env, pathA, tCfg(), 1)
	wantErr(t, "first call, unverified resolver", err, ErrTokenRegistryUnverified)

	_, err = w.e.createMarket(w.env(tCreator), pathA, tCfg(), 1)
	wantTrue(t, "second call, fake resolver", err == nil)
}

// productionResolver is what EVERY exported entry point uses. STAGE B: it is the
// GRC20 registry adapter. It must still fail closed on anything that is not a
// registered token (supersedes the Stage A assertion that it was the
// unverified resolver; the nil-Env.Tokens fail-closed path is covered by the
// tests above and is unchanged).
func TestProductionResolverFailsClosed(cur realm, t *testing.T) {
	r := productionResolver(cur)
	_, isAdapter := r.(grc20Resolver)
	wantTrue(t, "production resolver is the GRC20 adapter", isAdapter)

	// pathA is not a registry key at all.
	tok, err := r.Resolve(pathA)
	wantErr(t, "malformed key", err, ErrTokenKeyInvalid)
	wantTrue(t, "malformed key returns no token", tok == nil)

	// well-formed but not registered
	tok, err = r.Resolve("gno.land/r/test/nothere.NOPE")
	wantErr(t, "unregistered key", err, ErrTokenNotRegistered)
	wantTrue(t, "unregistered key returns no token", tok == nil)
}

// Through the REAL CreateMarket entry point (production resolver, no fake can
// be supplied), market creation aborts with the fail-closed error and nothing
// is created.
func TestActionCreateMarketFailsClosedWithProductionResolver(cur realm, t *testing.T) {
	savedEng := eng
	defer func() {
		eng = savedEng
		noCoins()
	}()
	eng = newEngine(initialAdmin)
	noCoins()

	wantPanic(t, "CreateMarket with production resolver", func() {
		xCreateMarketProd(cross(cur), userR(initialAdmin), pathA, tCfg(), 2)
	}, string(ErrTokenKeyInvalid))
	wantTrue(t, "no market allocated", eng.nextMarketID == 1)
	_, indexed := avlGet(eng.tokenIndex, pathA)
	wantTrue(t, "token not indexed", !indexed)
	wantTrue(t, "no audit entry", eng.audit.Size() == 0)
}

// The other three token-touching exported entry points must also fail closed.
// The market is created through the fake-resolver body (the production entry
// point cannot create one), then DepositCollateral, WithdrawCollateral and
// Liquidate are called through the REAL exported entry points: all must abort
// with the fail-closed error and move no token and change no state.
func TestActionTokenEntryPointsFailClosedWithProductionResolver(cur realm, t *testing.T) {
	a := newActWorld(cross(cur), t)
	defer a.restore()
	borrower := actAddr("borrower")
	liq := actAddr("liq")
	a.tok.bal[borrower] += 500
	a.tok.allow[borrower] += 500
	userBal, realmBal := a.tok.BalanceOf(borrower), a.tok.BalanceOf(a.self)

	noCoins()
	wantPanic(t, "DepositCollateral production", func() {
		xDepositCollateralProd(cross(cur), userR(borrower), a.id, 500)
	}, string(ErrTokenKeyInvalid))

	wantPanic(t, "WithdrawCollateral production", func() {
		xWithdrawCollateralProd(cross(cur), userR(borrower), a.id, 1)
	}, string(ErrTokenKeyInvalid))

	a.attach(1_000)
	before := a.snap()
	wantPanic(t, "Liquidate production", func() {
		xLiquidateProd(cross(cur), userR(liq), a.id, borrower, 0)
	}, string(ErrTokenKeyInvalid))

	if a.snap() != before {
		t.Fatalf("fail-closed calls changed state")
	}
	wantU(t, "user token balance unchanged", a.tok.BalanceOf(borrower), userBal)
	wantU(t, "realm token balance unchanged", a.tok.BalanceOf(a.self), realmBal)
	wantU(t, "no collateral credited", eng.getPos(a.id, borrower).CollateralAmount, 0)
	a.check(t)
}
