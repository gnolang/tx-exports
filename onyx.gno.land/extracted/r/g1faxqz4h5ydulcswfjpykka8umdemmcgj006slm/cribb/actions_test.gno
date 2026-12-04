package cribb

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strings"
	"testing"

	pcribb "gno.land/p/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"
)

// ACTION-LEVEL TESTS (actions.gno).
//
// Unlike cribb_test.gno (engine + in-memory fakes), these tests call the REAL
// exported entry points (Supply, Repay, Liquidate, Borrow, ...) through
// cross(cur). What is real here:
//   - crossing-call semantics and cur.Previous() caller identity
//   - chain/banker: the realm's ugnot balance, SendCoins payouts and refunds
//   - unsafe.OriginSend() and the cur.Previous().IsUserCall() payment guard
//   - runtime.ChainHeight()
//   - the engine, oracle and accounting (the global `eng`, a fresh instance per test)
// What is NOT real (see BUILD_STATUS.md):
//   - the GRC20 collateral token: a fakeToken is served by a fake TokenResolver
//     that is passed EXPLICITLY to the unexported createMarketWith /
//     depositCollateralWith / withdrawCollateralWith / liquidateWith bodies
//     (which hold all the real guards, Env construction and engine calls).
//     The exported CreateMarket/DepositCollateral/WithdrawCollateral/Liquidate
//     entry points are one-line wrappers that pass productionResolver(cur); the
//     fail-closed tests in resolver_test.gno drive THOSE with no fake available.
//     There is no package-level resolver or factory to swap, and the exported
//     entry points are never run with a fake resolver (see BUILD_STATUS.md).
//   - the chain transaction envelope. The unit-test VM cannot move coins from a
//     user to the realm; a test simulates the credit with testing.IssueCoins on
//     the realm address plus testing.SetOriginSend, which is what a real
//     MsgCall with `-send` produces.
//   - caller shapes are injected with testing.SetRealm; no real `maketx run`
//     transaction is executed (needs a node/txtar integration test).

const realmPkgPath = "gno.land/r/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"

const guardMsg = "payable functions must be called directly by a user"

func actAddr(name string) address {
	return chain.PackageAddress("gno.land/r/test/act/" + name)
}

// actResolver serves one fake collateral token for pathA only.
type actResolver struct{ tok *fakeToken }

func (r *actResolver) Resolve(path string) (CollateralToken, error) {
	if path == pathA {
		return r.tok, nil
	}
	return nil, ErrTokenNotRegistered
}

type actWorld struct {
	id       uint64
	tok      *fakeToken
	res      TokenResolver // fake resolver, passed explicitly to the *With bodies
	self     address
	savedEng *Engine
}

func (a *actWorld) restore() {
	eng = a.savedEng
	testing.SetOriginSend(nil)
}

// ---- crossing wrappers --------------------------------------------------
//
// testing.SetRealm only affects the frame that calls it, and only for a
// crossing function's own `cur`. So each entry point gets a thin crossing
// wrapper: it installs the caller realm `c` for ITS cur and then makes the real
// cross-realm call. The wrappers add no logic; they just let a test choose who
// the entry point sees as cur.Previous(). Call as w(cross(cur), caller, ...).

func userR(u address) runtime.Realm { return testing.NewUserRealm(u) }

// Wrappers for the four token-touching entry points take the resolver
// explicitly and call the unexported *With body; x<Name>Prod wrappers call the
// real exported entry point (production resolver, fails closed).
func xCreateMarket(cur realm, c runtime.Realm, tokens TokenResolver, path string, cfg pcribb.RiskConfig, q uint64) uint64 {
	testing.SetRealm(c)
	return createMarketWith(cross(cur), tokens, path, cfg, q)
}

func xCreateMarketProd(cur realm, c runtime.Realm, path string, cfg pcribb.RiskConfig, q uint64) uint64 {
	testing.SetRealm(c)
	return CreateMarket(cross(cur), path, cfg, q)
}

func xAddReporter(cur realm, c runtime.Realm, r address) {
	testing.SetRealm(c)
	AddReporter(cross(cur), r)
}

func xSubmitPrice(cur realm, c runtime.Realm, id, p uint64) {
	testing.SetRealm(c)
	SubmitPrice(cross(cur), id, p)
}

func xSupply(cur realm, c runtime.Realm, id, minShares uint64) uint64 {
	testing.SetRealm(c)
	return Supply(cross(cur), id, minShares)
}

func xWithdraw(cur realm, c runtime.Realm, id, assets, maxShares uint64) uint64 {
	testing.SetRealm(c)
	return Withdraw(cross(cur), id, assets, maxShares)
}

func xDepositCollateral(cur realm, c runtime.Realm, tokens TokenResolver, id, amt uint64) {
	testing.SetRealm(c)
	depositCollateralWith(cross(cur), tokens, id, amt)
}

func xDepositCollateralProd(cur realm, c runtime.Realm, id, amt uint64) {
	testing.SetRealm(c)
	DepositCollateral(cross(cur), id, amt)
}

func xWithdrawCollateralProd(cur realm, c runtime.Realm, id, amt uint64) {
	testing.SetRealm(c)
	WithdrawCollateral(cross(cur), id, amt)
}

func xBorrow(cur realm, c runtime.Realm, id, amt, maxDebtShares uint64) uint64 {
	testing.SetRealm(c)
	return Borrow(cross(cur), id, amt, maxDebtShares)
}

func xRepay(cur realm, c runtime.Realm, id uint64) uint64 {
	testing.SetRealm(c)
	return Repay(cross(cur), id)
}

func xLiquidate(cur realm, c runtime.Realm, tokens TokenResolver, id uint64, b address, minOut uint64) (uint64, uint64) {
	testing.SetRealm(c)
	return liquidateWith(cross(cur), tokens, id, b, minOut)
}

func xLiquidateProd(cur realm, c runtime.Realm, id uint64, b address, minOut uint64) (uint64, uint64) {
	testing.SetRealm(c)
	return Liquidate(cross(cur), id, b, minOut)
}

// attach simulates a MsgCall `-send amt ugnot` to this realm: the realm balance
// is credited BEFORE the call and the envelope reports the coins.
func (a *actWorld) attach(amt int64) {
	coins := chain.Coins{{Denom: "ugnot", Amount: amt}}
	testing.IssueCoins(a.self, coins)
	testing.SetOriginSend(coins)
}

// noCoins sets an empty envelope for non-payable calls.
func noCoins() { testing.SetOriginSend(nil) }

func realBalance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

// panicText runs f and returns the panic text ("" if it did not panic).
// Entry points are crossing functions, so their panics cross a realm boundary;
// plain recover() does not see those, the revive() builtin does.
func panicText(f func()) string {
	r := revive(f)
	if r == nil {
		return ""
	}
	switch x := r.(type) {
	case string:
		if x == "" {
			return "empty panic"
		}
		return x
	case error:
		return x.Error()
	}
	return "non-string panic"
}

func wantPanic(t *testing.T, label string, f func(), contains string) {
	t.Helper()
	msg := panicText(f)
	if msg == "" {
		t.Fatalf("%s: expected a panic containing %q, got none", label, contains)
	}
	if !strings.Contains(msg, contains) {
		t.Fatalf("%s: panic %q does not contain %q", label, msg, contains)
	}
}

// newActWorld installs a fresh engine and the fake collateral token resolver,
// then, through the REAL entry points, creates market 1 (token A), registers
// three reporters and submits an accepted price p0 (quorum 2).
// It is a crossing helper: call as newActWorld(cross(cur), t).
// The fake resolver is NOT installed anywhere global; it is a.res.
func newActWorld(cur realm, t *testing.T) *actWorld {
	a := &actWorld{
		tok:      newFakeToken(6),
		self:     chain.PackageAddress(realmPkgPath),
		savedEng: eng,
	}
	a.tok.self = a.self
	a.res = &actResolver{tok: a.tok}
	eng = newEngine(initialAdmin)

	noCoins()
	a.id = xCreateMarket(cross(cur), userR(initialAdmin), a.res, pathA, tCfg(), 2)
	for _, r := range []address{actAddr("rep1"), actAddr("rep2"), actAddr("rep3")} {
		xAddReporter(cross(cur), userR(initialAdmin), r)
	}
	actPrice(cross(cur), a, p0)
	return a
}

// actPrice has all three reporters submit price p. Call as actPrice(cross(cur), a, p).
func actPrice(cur realm, a *actWorld, p uint64) {
	noCoins()
	for _, r := range []address{actAddr("rep1"), actAddr("rep2"), actAddr("rep3")} {
		xSubmitPrice(cross(cur), userR(r), a.id, p)
	}
}

// check re-verifies accounting against the REAL realm balance.
func (a *actWorld) check(t *testing.T) {
	t.Helper()
	var sumCash uint64
	for id := uint64(1); id < eng.nextMarketID; id++ {
		ms, ok := eng.getMarket(id)
		if !ok {
			continue
		}
		if err := checkMarket(ms); err != nil {
			t.Fatalf("market %d: %s", id, err.Error())
		}
		var sShares, bShares, coll uint64
		prefix := padID(id) + "/"
		for i := 0; i < eng.positions.Size(); i++ {
			key, pv := eng.positions.GetByIndex(i)
			if len(key) < len(prefix) || key[:len(prefix)] != prefix {
				continue
			}
			p := pv.(pcribb.Position)
			sShares += p.SupplyShares
			bShares += p.BorrowShares
			coll += p.CollateralAmount
		}
		if sShares != ms.M.TotalSupplyShares || bShares != ms.M.TotalBorrowShares || coll != ms.TotalCollateral {
			t.Fatalf("market %d: position sums do not match market totals", id)
		}
		sumCash += ms.Cash
	}
	if sumCash != eng.totalCash {
		t.Fatalf("sum of market cash %d != totalCash %d", sumCash, eng.totalCash)
	}
	if bal := realBalance(a.self); bal < 0 || uint64(bal) < eng.totalCash {
		t.Fatalf("real realm balance %d does not back accounted cash %d", bal, eng.totalCash)
	}
	if eng.locked {
		t.Fatalf("reentrancy lock left set")
	}
}

// snapshot of everything a rejected payable call must leave untouched.
type actSnap struct {
	totalCash uint64
	realBal   int64
	ms        MarketState
	lender    pcribb.Position
	borrower  pcribb.Position
}

func (a *actWorld) snap() actSnap {
	ms, _ := eng.getMarket(a.id)
	return actSnap{
		totalCash: eng.totalCash,
		realBal:   realBalance(a.self),
		ms:        ms,
		lender:    eng.getPos(a.id, actAddr("lender")),
		borrower:  eng.getPos(a.id, actAddr("borrower")),
	}
}

// actOpenLoan: lender supplies 1e9 and borrower deposits 1e8 collateral and
// borrows 1.4e8, all through the real entry points.
// Call as actOpenLoan(cross(cur), a, t).
func actOpenLoan(cur realm, a *actWorld, t *testing.T) {
	lender, borrower := actAddr("lender"), actAddr("borrower")
	a.attach(1_000_000_000)
	xSupply(cross(cur), userR(lender), a.id, 0)

	a.tok.bal[borrower] += 100_000_000
	a.tok.allow[borrower] += 100_000_000
	noCoins()
	xDepositCollateral(cross(cur), userR(borrower), a.res, a.id, 100_000_000)

	noCoins()
	xBorrow(cross(cur), userR(borrower), a.id, 140_000_000, maxU64)
	a.check(t)
}

// ---------------------------------------------------------------------------
// Legitimate user payments through the real entry points
// ---------------------------------------------------------------------------

func TestActionSupplyByUser(cur realm, t *testing.T) {
	a := newActWorld(cross(cur), t)
	defer a.restore()
	lender := actAddr("lender")

	a.attach(1_000_000_000)
	shares := xSupply(cross(cur), userR(lender), a.id, 0)
	if shares == 0 {
		t.Fatalf("expected shares > 0")
	}
	pos := eng.getPos(a.id, lender)
	wantU(t, "lender shares", pos.SupplyShares, shares)
	ms, _ := eng.getMarket(a.id)
	wantU(t, "market cash", ms.Cash, 1_000_000_000)
	wantU(t, "totalCash", eng.totalCash, 1_000_000_000)
	wantU(t, "real realm balance", uint64(realBalance(a.self)), 1_000_000_000)
	a.check(t)
}

func TestActionBorrowRepayAndRefundByUser(cur realm, t *testing.T) {
	a := newActWorld(cross(cur), t)
	defer a.restore()
	borrower := actAddr("borrower")
	actOpenLoan(cross(cur), a, t)

	// The borrow was paid out by the real banker.
	wantU(t, "borrower received ugnot", uint64(realBalance(borrower)), 140_000_000)
	wantU(t, "realm balance after borrow", uint64(realBalance(a.self)), 860_000_000)

	// Overpay: debt is 1.4e8, attach 2e8 -> applied 1.4e8, 6e7 refunded by the real banker.
	a.attach(200_000_000)
	applied := xRepay(cross(cur), userR(borrower), a.id)
	wantU(t, "applied", applied, 140_000_000)
	wantU(t, "borrower ugnot (borrowed + refund)", uint64(realBalance(borrower)), 200_000_000)
	pos := eng.getPos(a.id, borrower)
	wantU(t, "debt cleared", pos.BorrowShares, 0)
	wantU(t, "realm balance", uint64(realBalance(a.self)), 1_000_000_000)
	a.check(t)
}

func TestActionLiquidateByUser(cur realm, t *testing.T) {
	a := newActWorld(cross(cur), t)
	defer a.restore()
	borrower, liq := actAddr("borrower"), actAddr("liquidator")
	actOpenLoan(cross(cur), a, t)

	// -15%: inside the 20% oracle band, makes the position liquidatable.
	actPrice(cross(cur), a, 1_700_000_000_000)

	a.attach(1_000_000_000)
	repaid, seized := xLiquidate(cross(cur), userR(liq), a.res, a.id, borrower, 43_235_294)
	wantU(t, "repaid (close factor 50%)", repaid, 70_000_000)
	wantU(t, "seized incl. bonus", seized, 43_235_294)
	wantU(t, "unused ugnot refunded by real banker", uint64(realBalance(liq)), 930_000_000)
	wantU(t, "liquidator received collateral", a.tok.bal[liq], 43_235_294)
	wantU(t, "realm balance (= cash 860M + 70M repaid)", uint64(realBalance(a.self)), 930_000_000)
	a.check(t)
}

// ---------------------------------------------------------------------------
// Rejected non-user callers: payable functions
// ---------------------------------------------------------------------------

// nonUserShapes are the caller realms the payment guard must refuse.
func nonUserShapes(attacker address) []runtime.Realm {
	return []runtime.Realm{
		// An uploaded code realm acting as an intermediary / wrapper.
		testing.NewCodeRealm("gno.land/r/attacker/wrapper"),
		// The ephemeral realm of `gnokey maketx run`: pkgPath gno.land/e/<addr>/run
		// with the SAME address. IsUser() is true for it; IsUserCall() is false.
		runtime.NewRealm(attacker, "gno.land/e/"+string(attacker)+"/run"),
	}
}

var nonUserNames = []string{"intermediary code realm", "maketx run ephemeral realm"}

func TestActionShapesAreWhatWeThinkTheyAre(t *testing.T) {
	// Guards the test fixtures themselves: if the harness ever changed what
	// these constructors mean, the rejection tests below would be meaningless.
	u := actAddr("attacker")
	run := runtime.NewRealm(u, "gno.land/e/"+string(u)+"/run")
	if !run.IsUserRun() || !run.IsUser() || run.IsUserCall() {
		t.Fatalf("maketx-run fixture: IsUserRun=%v IsUser=%v IsUserCall=%v", run.IsUserRun(), run.IsUser(), run.IsUserCall())
	}
	code := testing.NewCodeRealm("gno.land/r/attacker/wrapper")
	if code.IsUser() || code.IsUserCall() || !code.IsCode() {
		t.Fatalf("code-realm fixture wrong")
	}
	eoa := testing.NewUserRealm(u)
	if !eoa.IsUserCall() {
		t.Fatalf("EOA fixture should be IsUserCall")
	}
}

func TestActionPayableRejectsNonUserCallers(cur realm, t *testing.T) {
	a := newActWorld(cross(cur), t)
	defer a.restore()
	actOpenLoan(cross(cur), a, t)
	actPrice(cross(cur), a, 1_700_000_000_000) // liquidatable, so Liquidate WOULD succeed for a user
	attacker := actAddr("attacker")
	borrower := actAddr("borrower")

	for i, shape := range nonUserShapes(attacker) {
		name := nonUserNames[i]
		// The wrapper kept the user's coins: the envelope claims 1e9 ugnot but
		// NOTHING was credited to the realm. Without the guard this is exactly
		// the fictitious-payment shape.
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000_000}})
		before := a.snap()

		wantPanic(t, name+" Supply", func() { xSupply(cross(cur), shape, a.id, 0) }, guardMsg)
		wantPanic(t, name+" Repay", func() { xRepay(cross(cur), shape, a.id) }, guardMsg)
		wantPanic(t, name+" Liquidate", func() { xLiquidate(cross(cur), shape, a.res, a.id, borrower, 0) }, guardMsg)

		if a.snap() != before {
			t.Fatalf("%s: rejected calls changed state", name)
		}
		wantU(t, name+" attacker gained no ugnot", uint64(realBalance(attacker)), 0)
		wantU(t, name+" attacker gained no collateral", a.tok.bal[attacker], 0)
		a.check(t)
	}
}

// Even when the intermediary really forwards coins into the realm (credited),
// a non-user caller is still rejected: the guard is about who may use the
// envelope, not about whether the balance happens to be there.
func TestActionPayableRejectsNonUserEvenIfCoinsArrived(cur realm, t *testing.T) {
	a := newActWorld(cross(cur), t)
	defer a.restore()
	attacker := actAddr("attacker")

	for i, shape := range nonUserShapes(attacker) {
		name := nonUserNames[i]
		a.attach(500_000_000)
		wantPanic(t, name, func() { xSupply(cross(cur), shape, a.id, 0) }, guardMsg)
		wantU(t, name+" no shares minted", eng.getPos(a.id, attacker).SupplyShares, 0)
		wantU(t, name+" no cash accounted", eng.totalCash, 0)
		// The credited coins are unaccounted donations: they never entered the
		// books, and the backing invariant still holds (balance >= accounted cash).
		a.check(t)
	}
}

// Non-payable functions need no caller restriction: they only reject attached
// coins, and stay callable by realms (composability is preserved).
func TestActionNonPayableRejectsCoinsButAllowsRealmCallers(cur realm, t *testing.T) {
	a := newActWorld(cross(cur), t)
	defer a.restore()
	actOpenLoan(cross(cur), a, t)
	borrower := userR(actAddr("borrower"))

	// Attached coins to a non-payable function are rejected (they would be stranded).
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	wantPanic(t, "Withdraw with coins", func() { xWithdraw(cross(cur), borrower, a.id, 1, maxU64) }, "does not accept coins")
	wantPanic(t, "Borrow with coins", func() { xBorrow(cross(cur), borrower, a.id, 1, maxU64) }, "does not accept coins")
	wantPanic(t, "DepositCollateral with coins", func() { xDepositCollateral(cross(cur), borrower, a.res, a.id, 1) }, "does not accept coins")
	a.check(t)

	// With no coins, a position owned by a code realm works: it is keyed by that
	// realm's own address and funded by that realm.
	vault := testing.NewCodeRealm("gno.land/r/partner/vault")
	v := vault.Address()
	a.tok.bal[v] += 1_000_000
	a.tok.allow[v] += 1_000_000
	noCoins()
	xDepositCollateral(cross(cur), vault, a.res, a.id, 1_000_000)
	wantU(t, "realm-owned collateral", eng.getPos(a.id, v).CollateralAmount, 1_000_000)
	a.check(t)
}

// ---------------------------------------------------------------------------
// Attachment validation through the real OriginSend path (user caller)
// ---------------------------------------------------------------------------

func TestActionPayableAttachmentValidation(cur realm, t *testing.T) {
	a := newActWorld(cross(cur), t)
	defer a.restore()
	lender := userR(actAddr("lender"))
	before := a.snap()

	noCoins()
	wantPanic(t, "no coins", func() { xSupply(cross(cur), lender, a.id, 0) }, "exactly one coin")

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5}, {Denom: "uatom", Amount: 5}})
	wantPanic(t, "two coins", func() { xSupply(cross(cur), lender, a.id, 0) }, "exactly one coin")

	testing.SetOriginSend(chain.Coins{{Denom: "uatom", Amount: 5}})
	wantPanic(t, "wrong denom", func() { xSupply(cross(cur), lender, a.id, 0) }, "only a positive ugnot")

	if a.snap() != before {
		t.Fatalf("rejected attachments changed state")
	}
	a.check(t)
}

// A user call whose envelope was NOT actually credited to the realm must fail
// closed through the engine's native-backing check (defence in depth).
func TestActionUncreditedUserEnvelopeFailsClosed(cur realm, t *testing.T) {
	a := newActWorld(cross(cur), t)
	defer a.restore()
	lender := userR(actAddr("lender"))

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000_000}}) // not issued to realm
	wantPanic(t, "uncredited", func() { xSupply(cross(cur), lender, a.id, 0) }, "does not back accounted cash")
}
