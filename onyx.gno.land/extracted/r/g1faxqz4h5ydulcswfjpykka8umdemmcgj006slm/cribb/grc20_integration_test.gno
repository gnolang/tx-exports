package cribb

import (
	"chain"
	"chain/runtime"
	"testing"

	"gno.land/r/test/cribbtok"
	"gno.land/r/test/cribbtok8"
)

// STAGE B INTEGRATION TESTS against a REAL GRC20 token (gno.land/p/nt/grc20/v0)
// registered in the REAL registry (gno.land/r/nt/grc20reg/v0). The only fixture
// code is the token realm itself (r/test/cribbtok*), which exists solely under
// test. Every Cribb call below goes through the REAL exported entry points with
// the production resolver; nothing is injected.

const (
	keyCTK  = "gno.land/r/test/cribbtok.CTK"
	keyCTK8 = "gno.land/r/test/cribbtok8.CTK8"
)

func fxFaucet(cur realm, c runtime.Realm, to address, amt int64) {
	testing.SetRealm(c)
	cribbtok.Faucet(cross(cur), to, amt)
}

func fxApprove(cur realm, c runtime.Realm, spender address, amt int64) {
	testing.SetRealm(c)
	cribbtok.Approve(cross(cur), spender, amt)
}

func fxBurn(cur realm, c runtime.Realm, from address, amt int64) {
	testing.SetRealm(c)
	cribbtok.Burn(cross(cur), from, amt)
}

type gWorld struct {
	id    uint64
	self  address
	saved *Engine
	base  uint64 // realm's CTK balance when the world was created (token ledgers persist across tests)
}

func (w *gWorld) restore() {
	eng = w.saved
	testing.SetOriginSend(nil)
}

func (w *gWorld) attach(amt int64) {
	coins := chain.Coins{{Denom: "ugnot", Amount: amt}}
	testing.IssueCoins(w.self, coins)
	testing.SetOriginSend(coins)
}

func gAddr(n string) address { return chain.PackageAddress("gno.land/r/test/g20/" + n) }

func gPrice(cur realm, w *gWorld, p uint64) {
	noCoins()
	for _, n := range []string{"rep1", "rep2", "rep3"} {
		xSubmitPrice(cross(cur), userR(gAddr(n)), w.id, p)
	}
}

// newGWorld creates market 1 for the real token THROUGH THE REAL CreateMarket.
func newGWorld(cur realm, t *testing.T) *gWorld {
	w := &gWorld{self: chain.PackageAddress(realmPkgPath), saved: eng}
	w.base = uint64(cribbtok.BalanceOf(w.self))
	eng = newEngine(initialAdmin)
	noCoins()
	w.id = xCreateMarketProd(cross(cur), userR(initialAdmin), keyCTK, tCfg(), 2)
	for _, n := range []string{"rep1", "rep2", "rep3"} {
		xAddReporter(cross(cur), userR(initialAdmin), gAddr(n))
	}
	gPrice(cross(cur), w, p0)
	return w
}

// gOpenLoan: lender supplies 1e9 ugnot; borrower gets 1e8 CTK, approves, deposits and borrows 1.4e8.
func gOpenLoan(cur realm, w *gWorld) {
	lender, borrower := gAddr("lender"), gAddr("borrower")
	w.attach(1_000_000_000)
	xSupply(cross(cur), userR(lender), w.id, 0)
	noCoins()
	fxFaucet(cross(cur), userR(borrower), borrower, 100_000_000)
	fxApprove(cross(cur), userR(borrower), w.self, 100_000_000)
	xDepositCollateralProd(cross(cur), userR(borrower), w.id, 100_000_000)
	xBorrow(cross(cur), userR(borrower), w.id, 140_000_000, maxU64)
}

func (w *gWorld) checkTokenBacking(t *testing.T) {
	t.Helper()
	ms, _ := eng.getMarket(w.id)
	if got := uint64(cribbtok.BalanceOf(w.self)) - w.base; got < ms.TotalCollateral {
		t.Fatalf("real token balance %d does not back accounted collateral %d", got, ms.TotalCollateral)
	}
	if eng.locked {
		t.Fatalf("lock left set")
	}
}

func TestGRC20CreateMarketRealToken(cur realm, t *testing.T) {
	w := newGWorld(cross(cur), t)
	defer w.restore()
	ms, ok := eng.getMarket(w.id)
	wantTrue(t, "market exists", ok)
	wantTrue(t, "token path is the registry key", ms.TokenPath == keyCTK)

	noCoins()
	wantPanic(t, "decimals mismatch (token has 8, config says 6)", func() {
		xCreateMarketProd(cross(cur), userR(initialAdmin), keyCTK8, tCfg(), 2)
	}, string(ErrTokenDecimals))
	wantPanic(t, "duplicate", func() {
		xCreateMarketProd(cross(cur), userR(initialAdmin), keyCTK, tCfg(), 2)
	}, string(ErrDuplicateMarket))
	wantPanic(t, "unregistered", func() {
		xCreateMarketProd(cross(cur), userR(initialAdmin), "gno.land/r/test/ghost.GHO", tCfg(), 2)
	}, string(ErrTokenNotRegistered))
	wantPanic(t, "malformed", func() {
		xCreateMarketProd(cross(cur), userR(initialAdmin), "gno.land/r/test/cribbtok", tCfg(), 2)
	}, string(ErrTokenKeyInvalid))
	wantTrue(t, "only one market exists", eng.nextMarketID == 2)

	// an 8-decimal config matches the 8-decimal token
	cfg8 := tCfg()
	cfg8.CollateralDecimals = 8
	id2 := xCreateMarketProd(cross(cur), userR(initialAdmin), keyCTK8, cfg8, 2)
	wantU(t, "second market id", id2, 2)
	_ = cribbtok8.BalanceOf(w.self)
}

func TestGRC20DepositAndWithdrawMoveRealBalances(cur realm, t *testing.T) {
	w := newGWorld(cross(cur), t)
	defer w.restore()
	u := gAddr("user")
	noCoins()
	fxFaucet(cross(cur), userR(u), u, 500)

	wantTrue(t, "RealmAddress() is the realm's own address", address(RealmAddress()) == w.self)

	// no allowance granted to the Cribb realm
	wantPanic(t, "deposit without allowance", func() {
		xDepositCollateralProd(cross(cur), userR(u), w.id, 100)
	}, string(ErrTokenTransferFailed))
	wantU(t, "user balance untouched", uint64(cribbtok.BalanceOf(u)), 500)

	// allowance too small
	fxApprove(cross(cur), userR(u), w.self, 50)
	wantPanic(t, "deposit above allowance", func() {
		xDepositCollateralProd(cross(cur), userR(u), w.id, 100)
	}, string(ErrTokenTransferFailed))

	// balance too small (allowance granted to the address the REALM reports)
	fxApprove(cross(cur), userR(u), address(RealmAddress()), 10_000)
	wantPanic(t, "deposit above balance", func() {
		xDepositCollateralProd(cross(cur), userR(u), w.id, 501)
	}, string(ErrTokenTransferFailed))

	xDepositCollateralProd(cross(cur), userR(u), w.id, 100)
	wantU(t, "user token balance", uint64(cribbtok.BalanceOf(u)), 400)
	wantU(t, "realm token balance", uint64(cribbtok.BalanceOf(w.self))-w.base, 100)
	wantU(t, "allowance consumed", uint64(cribbtok.Allowance(u, w.self)), 9_900)
	wantU(t, "position collateral", eng.getPos(w.id, u).CollateralAmount, 100)
	w.checkTokenBacking(t)

	wantPanic(t, "withdraw more than deposited", func() {
		xWithdrawCollateralProd(cross(cur), userR(u), w.id, 101)
	}, string(ErrInsufficientCollateral))
	xWithdrawCollateralProd(cross(cur), userR(u), w.id, 40)
	wantU(t, "user token balance after withdraw", uint64(cribbtok.BalanceOf(u)), 440)
	wantU(t, "realm token balance after withdraw", uint64(cribbtok.BalanceOf(w.self))-w.base, 60)
	wantU(t, "position collateral after withdraw", eng.getPos(w.id, u).CollateralAmount, 60)
	w.checkTokenBacking(t)
}

func TestGRC20BorrowAndLiquidateMoveRealTokens(cur realm, t *testing.T) {
	w := newGWorld(cross(cur), t)
	defer w.restore()
	borrower, liq := gAddr("borrower"), gAddr("liquidator")
	gOpenLoan(cross(cur), w)
	wantU(t, "realm holds the collateral", uint64(cribbtok.BalanceOf(w.self))-w.base, 100_000_000)
	w.checkTokenBacking(t)

	// a healthy borrower cannot be liquidated
	w.attach(1_000_000_000)
	wantPanic(t, "liquidate healthy", func() {
		xLiquidateProd(cross(cur), userR(liq), w.id, borrower, 0)
	}, "not liquidatable")

	gPrice(cross(cur), w, 1_700_000_000_000) // -15%, inside the 20% band
	w.attach(1_000_000_000)
	repaid, seized := xLiquidateProd(cross(cur), userR(liq), w.id, borrower, 43_235_294)
	wantU(t, "repaid (close factor 50%)", repaid, 70_000_000)
	wantU(t, "seized incl. bonus", seized, 43_235_294)
	wantU(t, "liquidator real token balance", uint64(cribbtok.BalanceOf(liq)), 43_235_294)
	wantU(t, "realm real token balance", uint64(cribbtok.BalanceOf(w.self))-w.base, 100_000_000-43_235_294)
	wantU(t, "borrower collateral", eng.getPos(w.id, borrower).CollateralAmount, 100_000_000-43_235_294)
	w.checkTokenBacking(t)
}

// A token issuer can burn the realm's balance. The deposit/withdraw solvency
// checks must refuse to operate on an under-backed market rather than credit.
func TestGRC20IssuerBurnBlocksOperations(cur realm, t *testing.T) {
	w := newGWorld(cross(cur), t)
	defer w.restore()
	u := gAddr("burnuser")
	noCoins()
	fxFaucet(cross(cur), userR(u), u, 1_000)
	fxApprove(cross(cur), userR(u), w.self, 1_000)
	xDepositCollateralProd(cross(cur), userR(u), w.id, 600)

	// issuer burns so that the realm holds only 300 while 600 is accounted
	held := uint64(cribbtok.BalanceOf(w.self))
	fxBurn(cross(cur), userR(gAddr("issuer")), w.self, int64(held-300))
	wantU(t, "realm now under-backed", uint64(cribbtok.BalanceOf(w.self)), 300)
	wantPanic(t, "withdraw from under-backed market", func() {
		xWithdrawCollateralProd(cross(cur), userR(u), w.id, 10)
	}, string(ErrCollateralInsolvent))
	wantPanic(t, "deposit into under-backed market", func() {
		xDepositCollateralProd(cross(cur), userR(u), w.id, 100)
	}, string(ErrCollateralInsolvent))
	wantU(t, "accounted collateral unchanged", eng.getPos(w.id, u).CollateralAmount, 600)
	// NOT asserted: the user's token balance after the aborted deposit. The unit-test
	// VM does not roll back another realm's state when a caught panic aborts the
	// call; on a real chain the whole transaction is discarded. That is an
	// UNVERIFIED assumption (needs a node run), see BUILD_STATUS.md.
}

func TestGRC20AdapterUnits(cur realm, t *testing.T) {
	r := productionResolver(cur)
	tok, err := r.Resolve(keyCTK)
	if err != nil || tok == nil {
		t.Fatalf("resolve registered token: %v", err)
	}
	wantU(t, "decimals", uint64(tok.Decimals()), 6)
	tok8, err := r.Resolve(keyCTK8)
	if err != nil {
		t.Fatalf("resolve 8-dec token: %v", err)
	}
	wantU(t, "decimals 8", uint64(tok8.Decimals()), 8)

	x, y := gAddr("x"), gAddr("y")
	wantNoPanicErr(t, "zero transfer", func() error { return tok.Transfer(x, 0) }, ErrZeroAmount)
	wantNoPanicErr(t, "transfer above int64", func() error { return tok.Transfer(x, maxInt64+1) }, ErrBadAmount)
	wantNoPanicErr(t, "transferFrom above int64", func() error { return tok.TransferFrom(y, x, maxInt64+1) }, ErrBadAmount)
	wantNoPanicErr(t, "transferFrom zero", func() error { return tok.TransferFrom(y, x, 0) }, ErrZeroAmount)
	held := uint64(cribbtok.BalanceOf(chain.PackageAddress(realmPkgPath)))
	wantNoPanicErr(t, "transfer more than the realm holds", func() error { return tok.Transfer(x, held+1) }, ErrCollateralInsolvent)
}

// wantNoPanicErr requires f to RETURN `want` (not panic): the adapter must reject
// bad input itself instead of letting the registry abort.
func wantNoPanicErr(t *testing.T, label string, f func() error, want error) {
	t.Helper()
	var got error
	panicked := ""
	// revive() sees panics that crossed a realm boundary (e.g. from grc20reg);
	// recover() sees same-realm panics. Use both.
	if r := revive(func() {
		defer func() {
			if x := recover(); x != nil {
				panicked = "panic"
			}
		}()
		got = f()
	}); r != nil {
		panicked = "panic"
	}
	if panicked != "" {
		t.Fatalf("%s: adapter panicked instead of returning %s", label, want.Error())
	}
	if got != want {
		t.Fatalf("%s: expected error %v, got %v", label, want, got)
	}
}

func TestValidTokenKey(t *testing.T) {
	good := []string{keyCTK, keyCTK8, "gno.land/r/demo/defi/foo20.FOO", "gno.land/r/a_b-c/x.Y1"}
	bad := []string{
		"", "gno.land/r/", "gno.land/r/x", "gno.land/r/x.", "gno.land/r/.X", "gno.land/p/x.Y",
		"gno.land/r/x/y", "gno.land/r/x y.Z", "gno.land/r/x.Z\n", "gno.land/r/x.Z/", "gno.land/r/a.b/c",
		"gno.land/r/x.Z;", "GNO.land/r/x.Z",
	}
	for _, k := range good {
		wantTrue(t, "good key "+k, validTokenKey(k))
	}
	for _, k := range bad {
		wantTrue(t, "bad key "+k, !validTokenKey(k))
	}
	long := "gno.land/r/"
	for len(long) < 300 {
		long += "a"
	}
	wantTrue(t, "too long", !validTokenKey(long+".X"))
}
