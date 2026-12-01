// Tests for the Waag bank realm (M7.3).
//
// Harness inherited from the demo realm's tests (verified against
// gnolang/gno v1.8.0):
//
//   - CROSSING calls panic ACROSS a realm boundary; only the test-mode
//     builtin revive() catches them -> mustAbort / mustAbortContaining.
//     Crossing here: every exported bank entry (Faucet, Deposit, Withdraw,
//     AddCollateral, RemoveCollateral, Borrow, Repay, Liquidate, Transfer)
//     and the imported oracle's RegisterSource/SubmitPrice.
//   - PLAIN calls are ordinary panics that defer/recover catches ->
//     mustPanic (Render probes, pure getters).
//   - testing.SetRealm walks to the first non-testing frame and mutates
//     THAT frame's cur: helpers that cross must take `cur realm` and call
//     cross(cur) inside themselves (demo_test.gno learned this the hard
//     way; the note there applies verbatim here).
//
// Native-coin plumbing (verified against gnovm/tests/stdlibs/testing and
// the dao treasury tests):
//   - testing.IssueCoins credits coins to an address (used to make the
//     realm's custody match what a real -send would have delivered).
//   - testing.SetOriginSend fakes the coins attached to the current call,
//     which unsafe.OriginSend() then reports inside the realm.
//   - banker.NewReadonlyBanker().GetCoin reads any balance, no realm needed.
//
// Heights increase across the whole binary in FILE-NAME order:
// bank_test 500-2100, borrow_test 10000-11200, custody_test 20000-33400,
// liquidate_test 40000-40300. Every test publishes a fresh median at its
// own height via setupBank, so no outcome depends on execution order
// EXCEPT the oracle's published-median history: movePrice walks the median
// in <=9% steps (the deviation guard allows <=10%) from wherever the
// previous test left it. The helper tracks that in curMedian.
package bank

import (
	"fmt"
	"strings"
	"testing"

	"chain"
	"chain/banker"
	"chain/runtime"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/feedmath/v0"
	"gno.land/p/nt/avl/v0"
	oracle "gno.land/r/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/oracle/v1"
)

// The real testnet keys from the master doc §5 (same as the demo tests):
// a test that passes here also passes against the deployed oracle.
var (
	alice     = address("g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh") // admin/deployer
	kucoinKey = address("g1dg7cgrdevgt80c7m5x3vy6k2dywts9hkrptpw0")
	krakenKey = address("g1lhmlntfyxgtax4hwrtwtts80qga5h3m0e892kh")

	// Test addresses generated offline (m7_bank_crosscheck.py; the bech32
	// encoder was verified by round-tripping the four live keys above, and
	// every address below decodes with a valid checksum). The grc20 ledger
	// validates addresses, so the examples' "addr0"-style literals cannot
	// be used here. Payloads are readable 20-byte strings, e.g.
	// "waag-bank-test-bob!!".
	bob      = address("g1waskzeedvfsku6edw3jhxapdvfhkygfpufyz8r") // saver
	carol    = address("g1waskzeedvfsku6edw3jhxapdvdshymmv3rzv3r") // borrower
	dave     = address("g1waskzeedvfsku6edw3jhxapdv3shvefpg897av") // liquidator
	erin     = address("g1waskzeedvfsku6edw3jhxapdv4exjm3pevgdvf") // donor
	testDump = address("g1waskzeedvfsku6edw3jhxapdv36k6upp90tqyd") // drained test GNOT
)

var testUsers = []address{bob, carol, dave, erin, alice}

// sourcesRegistered remembers the feeder registration (once per binary;
// oracle state persists across tests and cannot be reset from outside).
var sourcesRegistered bool

// curMedian tracks the oracle's last published median so movePrice can walk
// it within the deviation guard. Zero = nothing published yet in this binary.
var curMedian feedmath.Price

// baseline price most tests use: $0.045 per GNOT, chosen so 1,000 GNOT of
// collateral values at exactly 45,000,000 micro-USD and the 70% LTV
// headroom is exactly 31,500,000 micro-WUSD.
const basePrice = feedmath.Price(45000)

// ---- oracle plumbing (demo pattern) ------------------------------------------

func ensureSources(cur realm) {
	if sourcesRegistered {
		return
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	oracle.RegisterSource(cross(cur), "coingecko", Asset, address("g1kenddl5kj9x67vu65gp2zx6yfyy9fqgq7nutcw"))
	oracle.RegisterSource(cross(cur), "kraken", Asset, krakenKey)
	oracle.RegisterSource(cross(cur), "kucoin", Asset, kucoinKey)
	sourcesRegistered = true
}

func submitAs(cur realm, key address, sourceID string, price feedmath.Price) {
	testing.SetRealm(testing.NewUserRealm(key))
	oracle.SubmitPrice(cross(cur), sourceID, Asset, price)
}

// submitBothAt publishes `price` as the exact median at the CURRENT height
// (both sources submit the same number, so the median is that number with
// no rounding to model).
func submitBothAt(cur realm, price feedmath.Price) {
	submitAs(cur, kucoinKey, "kucoin", price)
	submitAs(cur, krakenKey, "kraken", price)
}

// movePrice walks the published median from curMedian to target in steps of
// at most 9% (the oracle's deviation guard rejects anything above 10%).
// Same-height submissions throughout: freshness is age-based (300 blocks),
// so all steps stay fresh at the test's height. When target == curMedian it
// still submits once as a REFRESH: the staleness window keeps running even
// when the median does not move, and re-submitting the same price is a
// zero-deviation no-op for the guard. (The offline ladder model in
// m7_bank_crosscheck.py checks every step of every walk the tests use,
// including the pair-median publish between the two submissions.)
func movePrice(cur realm, target feedmath.Price) {
	if curMedian == 0 {
		submitBothAt(cur, target)
		curMedian = target
		return
	}
	p := int64(curMedian)
	t := int64(target)
	steps := 0
	for p != t {
		delta := t - p
		limit := p * 9 / 100
		if limit == 0 {
			limit = 1
		}
		step := t
		if delta > limit {
			step = p + limit
		} else if delta < -limit {
			step = p - limit
		}
		submitBothAt(cur, feedmath.Price(step))
		p = step
		steps++
	}
	if steps == 0 {
		submitBothAt(cur, target)
	}
	curMedian = target
}

// ---- bank state plumbing -------------------------------------------------------

// resetBank restores the pristine post-init state: seed-only pool, empty
// trees, zero counters, and CUSTODY back to baseline (realm GNOT drained,
// realm WUSD restored to exactly the seed, test users' WUSD burned) so
// every reconciliation assertion starts from zero.
func resetBank(cur realm) {
	drainTestGnot(cross(cur))

	if pb := Token.BalanceOf(poolAddr); pb > SeedMicroWUSD {
		checkErr(ledger.Burn(poolAddr, pb-SeedMicroWUSD))
	} else if pb < SeedMicroWUSD {
		checkErr(ledger.Mint(poolAddr, SeedMicroWUSD-pb))
	}
	for _, u := range testUsers {
		if b := Token.BalanceOf(u); b > 0 {
			checkErr(ledger.Burn(u, b))
		}
	}

	totalSupplied = SeedMicroWUSD
	totalShares = SeedMicroWUSD
	seedShares = SeedMicroWUSD
	totalBorrowed = 0
	totalBorrowShares = 0
	reserveMicro = 0
	totalCollateralUgnot = 0
	saverShares = avl.Tree{}
	vaults = avl.Tree{}
	lastAccrualHeight = runtime.ChainHeight()
}

// drainTestGnot empties the realm's native balance into testDump. It must be
// crossed INTO (fresh realm frame) because the RealmSend banker validates
// that its cur is the live realm.
func drainTestGnot(cur realm) {
	bal := banker.NewReadonlyBanker().GetCoin(poolAddr, "ugnot")
	if bal > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(poolAddr, testDump, chain.Coins{chain.NewCoin("ugnot", bal)})
	}
}

// setupBank is the one-call test preamble: sources registered, height set,
// state pristine, median published at `price` and fresh at height h.
func setupBank(cur realm, h int64, price feedmath.Price) {
	ensureSources(cur)
	testing.SetHeight(h)
	resetBank(cur)
	movePrice(cur, price)
}

// ugnotBalance reads any address's native balance (no realm needed).
func ugnotBalance(who address) int64 {
	return banker.NewReadonlyBanker().GetCoin(who, "ugnot")
}

// ---- call helpers (each crosses from the test frame) -----------------------------

func faucetAs(cur realm, who address, amount int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	Faucet(cross(cur), amount)
}

// addCollateralAs simulates `who` sending amountUgnot with the call: the
// coins are credited to the pool (what the VM does with a real -send) and
// announced via OriginSend (what unsafe.OriginSend() then reports).
func addCollateralAs(cur realm, who address, amountUgnot int64) {
	testing.IssueCoins(poolAddr, chain.NewCoins(chain.NewCoin("ugnot", amountUgnot)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", amountUgnot)))
	testing.SetRealm(testing.NewUserRealm(who))
	AddCollateral(cross(cur))
	testing.SetOriginSend(nil)
}

// ---- panic helpers: CROSSING calls (revive) -------------------------------------

func mustAbort(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Errorf("%s: expected an abort, got none", label)
	}
}

func mustNotAbort(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r != nil {
		t.Errorf("%s: unexpected abort: %v", label, r)
	}
}

func mustAbortContaining(t *testing.T, label, needle string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Errorf("%s: expected an abort, got none", label)
		return
	}
	msg := fmt.Sprint(r)
	if !strings.Contains(msg, needle) {
		t.Errorf("%s: abort message %q does not contain %q", label, msg, needle)
	}
}

// ---- panic helpers: PLAIN calls (defer/recover) ----------------------------------

func didPanic(fn func()) (did bool) {
	defer func() {
		if recover() != nil {
			did = true
		}
	}()
	fn()
	return false
}

func mustPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	if !didPanic(fn) {
		t.Errorf("%s: expected a panic, got none", label)
	}
}

func mustNotPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	if didPanic(fn) {
		t.Errorf("%s: unexpected panic", label)
	}
}

// ---- assertion helper --------------------------------------------------------------

func eq(t *testing.T, label string, got, want int64) {
	t.Helper()
	if got != want {
		t.Errorf("%s: got %d, want %d", label, got, want)
	}
}

// ==== TESTS ==========================================================================

// TestRenderBeforeRegistration MUST stay the first test in the binary: it
// exercises the one state that exists only before any setupBank runs - the
// oracle has never heard of the asset. The M7.3 gnodev rehearsal caught
// what 24 green tests missed, in two runs: plain recover() cannot catch a
// cross-realm panic (run 3: "oracle: unknown asset" killed the page), and
// revive() is test-mode only (run 4: "revive() not enabled" on a real
// chain). The production-safe design probes registration through
// oracle.Render, which cannot panic: the page must degrade with the frozen
// banner. Risk entries keep refusing - with the ORACLE's unknown-asset
// panic, which is refusal all the same; the deploy runbook (oracle
// answering before the bank is deployed) makes that state unreachable on a
// real chain.
func TestRenderBeforeRegistration(cur realm, t *testing.T) {
	testing.SetHeight(500)

	if assetRegistered() {
		t.Fatal("asset must not be registered before any RegisterSource")
	}

	var page string
	mustNotPanic(t, "rendering with an unregistered asset", func() { page = Render("") })
	for _, want := range []string{
		"*** FEED FROZEN ***",
		"oracle has no feed for GNOT",
		"(no open vaults)",
	} {
		if !strings.Contains(page, want) {
			t.Errorf("pre-registration page missing %q:\n%s", want, page)
		}
	}

	// AddCollateral stays open (no pricing). Borrow's gate read panics in
	// the oracle's own words; refusal is the safe direction.
	addCollateralAs(cur, bob, 1000000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "borrow with an unregistered asset", "unknown asset", func() {
		Borrow(cross(cur), 1000000)
	})
}

// TestSeedLockedAtDeploy proves the O26 bootstrap: init minted exactly the
// seed into the pool, the seed shares belong to NOBODY (not even the admin
// key can redeem them), and everything reconciles at genesis.
func TestSeedLockedAtDeploy(cur realm, t *testing.T) {
	setupBank(cur, 1000, basePrice)

	if Token == nil {
		t.Fatal("init must create the WUSD token")
	}
	if Token.GetName() != WUSDName || Token.GetSymbol() != WUSDSymbol {
		t.Errorf("token identity = %s/%s, want %s/%s",
			Token.GetName(), Token.GetSymbol(), WUSDName, WUSDSymbol)
	}
	eq(t, "decimals", GetDecimals(), 6)
	eq(t, "total supply at genesis", TotalSupply(), SeedMicroWUSD)
	eq(t, "pool holds the seed", Token.BalanceOf(poolAddr), SeedMicroWUSD)

	supplied, borrowed, reserve, cash, shares, collat, accruedThrough := PoolSnapshot()
	eq(t, "totalSupplied", supplied, SeedMicroWUSD)
	eq(t, "totalBorrowed", borrowed, 0)
	eq(t, "reserve", reserve, 0)
	eq(t, "cash", cash, SeedMicroWUSD)
	eq(t, "totalShares", shares, SeedMicroWUSD)
	eq(t, "collateral", collat, 0)
	eq(t, "accruedThrough", accruedThrough, 1000)
	eq(t, "SeedSharesLocked", SeedSharesLocked(), SeedMicroWUSD)
	eq(t, "GNOT custody", ugnotBalance(poolAddr), 0)

	// The lock is structural: no address holds seed shares. Even the
	// deployer/admin key has nothing to redeem.
	eq(t, "admin has no saver shares", SaverSharesOf(alice), 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	mustAbortContaining(t, "admin withdrawing seed shares", "not enough saver shares", func() {
		Withdraw(cross(cur), 1)
	})
	mustAbortContaining(t, "admin withdrawing the whole seed", "not enough saver shares", func() {
		Withdraw(cross(cur), SeedMicroWUSD)
	})

	// Invariant that must hold in EVERY later test: redeemable shares are
	// exactly totalShares minus the locked seed.
	eq(t, "redeemable share sum", totalShares-seedShares, 0)
}

// TestFaucetMintsCappedToCaller proves the O28 pipe: permissionless minting
// to the CALLER, hard-capped per press at the lendmath single-operation
// maximum so every minted amount stays a legal operand everywhere.
func TestFaucetMintsCappedToCaller(cur realm, t *testing.T) {
	setupBank(cur, 1100, basePrice)

	testing.SetRealm(testing.NewUserRealm(bob))
	mustNotAbort(t, "faucet 1 WUSD", func() { Faucet(cross(cur), 1000000) })
	eq(t, "bob balance", Token.BalanceOf(bob), 1000000)
	eq(t, "supply grew", TotalSupply(), SeedMicroWUSD+1000000)
	eq(t, "pool untouched by faucet", Token.BalanceOf(poolAddr), SeedMicroWUSD)

	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "faucet at the cap (1000 WUSD)", func() { Faucet(cross(cur), 1000000000) })
	eq(t, "carol balance", Token.BalanceOf(carol), 1000000000)
	mustAbort(t, "faucet over the cap", func() { Faucet(cross(cur), 1000000001) })
	mustAbort(t, "faucet zero", func() { Faucet(cross(cur), 0) })
	mustAbort(t, "faucet negative", func() { Faucet(cross(cur), -1) })
	eq(t, "carol balance unchanged after refusals", Token.BalanceOf(carol), 1000000000)

	// The faucet mints to the CALLER, never to the realm or anyone else.
	eq(t, "pool did not receive carol's mint", Token.BalanceOf(poolAddr), SeedMicroWUSD)
}

// TestDepositWithdrawHappy walks the saver lifecycle at the genesis share
// price (1.000000, seed-only pool): deposit mints shares 1:1 against the
// seed's 1e9, withdraw pays the exact pro-rata value back.
func TestDepositWithdrawHappy(cur realm, t *testing.T) {
	setupBank(cur, 1200, basePrice)

	faucetAs(cur, bob, 500000000) // 500 WUSD
	testing.SetRealm(testing.NewUserRealm(bob))
	mustNotAbort(t, "deposit 500 WUSD", func() { Deposit(cross(cur), 500000000) })

	// shares = 500e6 * 1e9 / 1e9 = 500e6 (price is exactly 1.0 pre-interest)
	eq(t, "bob shares", SaverSharesOf(bob), 500000000)
	eq(t, "bob wallet emptied", Token.BalanceOf(bob), 0)
	eq(t, "pool holds the deposit", Token.BalanceOf(poolAddr), 1500000000)
	supplied, _, _, cash, shares, _, _ := PoolSnapshot()
	eq(t, "totalSupplied", supplied, 1500000000)
	eq(t, "totalShares", shares, 1500000000)
	eq(t, "cash", cash, 1500000000)
	eq(t, "redeemable share sum invariant", shares-seedShares, SaverSharesOf(bob))

	// Half exit: amount = 250e6 * 1.5e9 / 1.5e9 = 250e6 exactly.
	mustNotAbort(t, "withdraw half", func() { Withdraw(cross(cur), 250000000) })
	eq(t, "bob paid", Token.BalanceOf(bob), 250000000)
	eq(t, "bob shares left", SaverSharesOf(bob), 250000000)

	// Full exit back to the pristine seed state.
	mustNotAbort(t, "withdraw the rest", func() { Withdraw(cross(cur), 250000000) })
	eq(t, "bob fully paid", Token.BalanceOf(bob), 500000000)
	eq(t, "bob shares gone", SaverSharesOf(bob), 0)
	eq(t, "pool back to seed", Token.BalanceOf(poolAddr), SeedMicroWUSD)
	supplied2, _, _, _, shares2, _, _ := PoolSnapshot()
	eq(t, "supplied back to seed", supplied2, SeedMicroWUSD)
	eq(t, "shares back to seed", shares2, SeedMicroWUSD)

	// Guard rails. SetRealm must run in the TEST BODY (it mutates this
	// frame's cur); the closures below capture the mutated value.
	testing.SetRealm(testing.NewUserRealm(dave))
	mustAbortContaining(t, "deposit without dollars", "insufficient WUSD", func() {
		Deposit(cross(cur), 1000000)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "withdraw more shares than held", "not enough saver shares", func() {
		Withdraw(cross(cur), 1)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbort(t, "withdraw zero shares", func() {
		Withdraw(cross(cur), 0)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbort(t, "deposit over the single-operation cap", func() {
		Deposit(cross(cur), 1000000001)
	})
}

// TestRoundingAttackIsDead is the realm-level proof of O26/shares.gno: with
// the seed in place, the first user deposit is priced against 1e9 existing
// shares (never 1:1-from-zero), and a direct donation to the pool address
// cannot move the share price at all - pricing runs off the accounting
// totals, not the token balance, so the donate-then-round-to-zero attack
// has no lever here.
func TestRoundingAttackIsDead(cur realm, t *testing.T) {
	setupBank(cur, 1300, basePrice)

	// Attacker-style first deposit: ONE micro-WUSD. In a bare vault this is
	// the attack's opening move; here it simply buys 1 share at price 1.0.
	faucetAs(cur, dave, 1)
	testing.SetRealm(testing.NewUserRealm(dave))
	mustNotAbort(t, "dave deposits 1 micro-WUSD", func() { Deposit(cross(cur), 1) })
	eq(t, "dave got exactly one share", SaverSharesOf(dave), 1)

	// The "donation": erin transfers dollars straight to the pool address,
	// bypassing Deposit. In a balance-priced vault this spikes the share
	// price; here the accounting totals never see it.
	faucetAs(cur, erin, 500000000)
	testing.SetRealm(testing.NewUserRealm(erin))
	mustNotAbort(t, "erin donates to the pool address", func() {
		Transfer(cross(cur), poolAddr, 500000000)
	})
	eq(t, "donation landed physically", Token.BalanceOf(poolAddr), SeedMicroWUSD+1+500000000)
	supplied, _, _, cash, shares, _, _ := PoolSnapshot()
	eq(t, "donation did NOT touch totalSupplied", supplied, SeedMicroWUSD+1)
	eq(t, "donation did NOT touch totalShares", shares, SeedMicroWUSD+1)
	eq(t, "share price still 1.0 for dave", SaverBalanceMicro(dave), 1)

	// The victim: carol deposits after the donation and gets the SAME fair
	// shares she would have gotten without it - not zero, not rounded away.
	faucetAs(cur, carol, 100000000)
	testing.SetRealm(testing.NewUserRealm(carol))
	mustNotAbort(t, "carol deposits 100 WUSD", func() { Deposit(cross(cur), 100000000) })
	eq(t, "carol shares are fair", SaverSharesOf(carol), 100000000)
	mustNotAbort(t, "carol withdraws everything", func() { Withdraw(cross(cur), 100000000) })
	eq(t, "carol made whole to the unit", Token.BalanceOf(carol), 100000000)

	// The donation is orphaned dust: balance exceeds claims, and that is
	// the documented reconciliation direction (claims <= balance).
	eq(t, "cash accounting ignores the donation", poolCash(), cash)
	if Token.BalanceOf(poolAddr) < cash {
		t.Errorf("custody %d below claims %d", Token.BalanceOf(poolAddr), cash)
	}
}

// TestTransferWrapper covers the public WUSD surface: direct user moves,
// positive amounts only, no balance-less spending.
func TestTransferWrapper(cur realm, t *testing.T) {
	setupBank(cur, 1400, basePrice)

	faucetAs(cur, bob, 10000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustNotAbort(t, "bob sends 4 WUSD to carol", func() { Transfer(cross(cur), carol, 4000000) })
	eq(t, "bob balance", Token.BalanceOf(bob), 6000000)
	eq(t, "carol balance", Token.BalanceOf(carol), 4000000)
	mustAbort(t, "overdraft refused", func() { Transfer(cross(cur), carol, 6000001) })
	mustAbort(t, "zero transfer refused", func() { Transfer(cross(cur), carol, 0) })
	mustAbort(t, "negative transfer refused", func() { Transfer(cross(cur), carol, -1) })
	eq(t, "balances unchanged after refusals", Token.BalanceOf(carol), 4000000)
}

// TestNonUserCallRefused is the confused-deputy guard on every entry: a
// realm crossing in on a user's behalf is refused everywhere (the oracle
// and demo vault enforce the same rule).
func TestNonUserCallRefused(cur realm, t *testing.T) {
	setupBank(cur, 1500, basePrice)

	foreign := testing.NewCodeRealm("gno.land/r/demo/defi/foo20")
	testing.SetRealm(foreign)
	mustAbortContaining(t, "faucet via realm", "direct user call", func() { Faucet(cross(cur), 1000000) })
	testing.SetRealm(foreign)
	mustAbortContaining(t, "deposit via realm", "direct user call", func() { Deposit(cross(cur), 1000000) })
	testing.SetRealm(foreign)
	mustAbortContaining(t, "withdraw via realm", "direct user call", func() { Withdraw(cross(cur), 1) })
	testing.SetRealm(foreign)
	mustAbortContaining(t, "borrow via realm", "direct user call", func() { Borrow(cross(cur), 1000000) })
	testing.SetRealm(foreign)
	mustAbortContaining(t, "repay via realm", "direct user call", func() { Repay(cross(cur), 1000000) })
	testing.SetRealm(foreign)
	mustAbortContaining(t, "remove collateral via realm", "direct user call", func() {
		RemoveCollateral(cross(cur), 1)
	})
	testing.SetRealm(foreign)
	mustAbortContaining(t, "liquidate via realm", "direct user call", func() {
		Liquidate(cross(cur), carol, 1000000)
	})
	testing.SetRealm(foreign)
	mustAbortContaining(t, "transfer via realm", "direct user call", func() { Transfer(cross(cur), bob, 1) })
	testing.SetRealm(foreign)
	mustAbortContaining(t, "add collateral via realm", "direct user call", func() {
		AddCollateral(cross(cur))
	})
}

// TestRenderDashboard covers the public page in the answering state,
// including every disclosure line the owner decisions require.
func TestRenderDashboard(cur realm, t *testing.T) {
	setupBank(cur, 1600, basePrice)

	faucetAs(cur, bob, 500000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustNotAbort(t, "bob deposits", func() { Deposit(cross(cur), 500000000) })

	page := ""
	mustNotPanic(t, "rendering the dashboard", func() { page = Render("") })
	for _, want := range []string{
		"# The Waag - bank (WUSD money market)",
		"status: ANSWERING at $0.045000 per GNOT",
		"savings supplied: 1500.000000 WUSD",
		"borrowed out:     0.000000 WUSD",
		"GNOT collateral:  0.000000 GNOT",
		"savers: 1",
		"protocol seed: 1000.000000 WUSD deposited at deploy, locked forever",
		"unbounded testnet money, minted by the open faucet",
		"Rates are demo parameters, not a promise of returns.",
		"(no open vaults)",
	} {
		if !strings.Contains(page, want) {
			t.Errorf("dashboard missing %q:\n%s", want, page)
		}
	}

	help := ""
	mustNotPanic(t, "rendering help", func() { help = Render("help") })
	for _, want := range []string{
		"Faucet(amountMicroWUSD)",
		"Liquidate(borrower, repayMicroWUSD)",
		"we freeze before we lie",
	} {
		if !strings.Contains(help, want) {
			t.Errorf("help missing %q", want)
		}
	}

	if unknown := Render("bogus"); !strings.Contains(unknown, "unknown path: bogus") {
		t.Errorf("unknown path render wrong: %s", unknown)
	}
}

// TestRenderFrozenBanner proves the frozen page: staleness freezes the feed,
// the banner says so in plain words, and the open/closed split is stated.
func TestRenderFrozenBanner(cur realm, t *testing.T) {
	setupBank(cur, 1700, basePrice)

	faucetAs(cur, bob, 500000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustNotAbort(t, "bob deposits while fresh", func() { Deposit(cross(cur), 500000000) })

	testing.SetHeight(2100) // 400 blocks later; the staleness window is 300
	if feedAnswering() {
		t.Fatal("feed must be frozen 400 blocks after the last submission")
	}

	page := ""
	mustNotPanic(t, "rendering the frozen dashboard", func() { page = Render("") })
	for _, want := range []string{
		"*** FEED FROZEN ***",
		"only 0 of 2 required sources fresh",
		"Borrow, RemoveCollateral and Liquidate refuse while frozen.",
		"Repay, Withdraw, Deposit, AddCollateral and Faucet stay open.",
	} {
		if !strings.Contains(page, want) {
			t.Errorf("frozen dashboard missing %q:\n%s", want, page)
		}
	}

	// The exit promise: withdraw works with a dead feed.
	testing.SetRealm(testing.NewUserRealm(bob))
	mustNotAbort(t, "withdraw while frozen", func() { Withdraw(cross(cur), 500000000) })
	eq(t, "bob paid while frozen", Token.BalanceOf(bob), 500000000)
}
