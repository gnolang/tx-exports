package bank

import (
	"fmt"
	"strings"
	"testing"
)

// Test addresses generated offline for the v1 bank tests; every one decodes
// with a valid checksum, which the grc20 ledger requires.
var (
	alice    = address("g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh") // deployer and pause key
	bob      = address("g1waskzeedvfsku6edw3jhxapdvfhkygfpufyz8r")
	carol    = address("g1waskzeedvfsku6edw3jhxapdvdshymmv3rzv3r")
	dave     = address("g1waskzeedvfsku6edw3jhxapdv3shvefpg897av")
	erin     = address("g1waskzeedvfsku6edw3jhxapdv4exjm3pevgdvf")
	testDump = address("g1waskzeedvfsku6edw3jhxapdv36k6upp90tqyd")

	kucoinKey    = address("g1dg7cgrdevgt80c7m5x3vy6k2dywts9hkrptpw0")
	krakenKey    = address("g1lhmlntfyxgtax4hwrtwtts80qga5h3m0e892kh")
	coingeckoKey = address("g1kenddl5kj9x67vu65gp2zx6yfyy9fqgq7nutcw")
)

// ---- panic helpers: crossing calls (revive) ------------------------------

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

func mustNotAbort(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r != nil {
		t.Errorf("%s: unexpected abort: %v", label, r)
	}
}

// ---- panic helpers: plain calls (recover) --------------------------------

func mustNotPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	did := false
	func() {
		defer func() {
			if recover() != nil {
				did = true
			}
		}()
		fn()
	}()
	if did {
		t.Errorf("%s: unexpected panic", label)
	}
}

func eq(t *testing.T, label string, got, want int64) {
	t.Helper()
	if got != want {
		t.Errorf("%s: got %d, want %d", label, got, want)
	}
}

// ---- init and the empty bank ---------------------------------------------

func TestInitTokenIdentity(t *testing.T) {
	if got := Token.GetName(); got != WUSDName {
		t.Errorf("token name: got %q, want %q", got, WUSDName)
	}
	if got := Token.GetSymbol(); got != WUSDSymbol {
		t.Errorf("token symbol: got %q, want %q", got, WUSDSymbol)
	}
	if got := Token.GetDecimals(); got != WUSDDecimals {
		t.Errorf("token decimals: got %d, want %d", got, WUSDDecimals)
	}
	if got := PoolAddress().String(); got == "" {
		t.Errorf("pool address is empty")
	}
}

func TestInitEmptyBank(t *testing.T) {
	eq(t, "supply", TotalSupply(), 0)
	eq(t, "bob balance", BalanceOf(bob), 0)
	eq(t, "bob collateral", CollateralOf(bob), 0)
	eq(t, "bob debt", DebtOf(bob), 0)

	collateral, debt, pool, shares, reserveWusd, reserveGnot, badDebt, paused := PoolSnapshot()
	eq(t, "total collateral", collateral, 0)
	eq(t, "total debt", debt, 0)
	eq(t, "pool", pool, 0)
	eq(t, "shares", shares, 0)
	eq(t, "reserve WUSD", reserveWusd, 0)
	eq(t, "reserve GNOT", reserveGnot, 0)
	eq(t, "bad debt", badDebt, 0)
	if paused {
		t.Errorf("a freshly deployed bank must be open")
	}
}

func TestSupplyMatchesDebtAtDeploy(t *testing.T) {
	if TotalSupply() != totalDebtMicroWUSD {
		t.Errorf("supply %d does not match debt %d", TotalSupply(), totalDebtMicroWUSD)
	}
}

// ---- pause key -----------------------------------------------------------

func TestPauseIsAdminOnly(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbortContaining(t, "bob pauses", "not the admin", func() {
		Pause(cross(cur), true)
	})
	if Paused() {
		t.Errorf("bob's refused call changed the pause flag")
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	mustNotAbort(t, "admin pauses", func() {
		Pause(cross(cur), true)
	})
	if !Paused() {
		t.Errorf("admin pause did not set the flag")
	}

	page := ""
	mustNotPanic(t, "rendering paused", func() { page = Render("") })
	if !strings.Contains(page, "PAUSED") {
		t.Errorf("paused render does not say PAUSED")
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	mustNotAbort(t, "admin unpauses", func() {
		Pause(cross(cur), false)
	})
	if Paused() {
		t.Errorf("admin unpause did not clear the flag")
	}
}

func TestPauseRejectsRealmCall(cur realm, t *testing.T) {
	foreign := testing.NewCodeRealm("gno.land/r/demo/defi/foo20")
	testing.SetRealm(foreign)
	mustAbortContaining(t, "pause via realm", "direct user call", func() {
		Pause(cross(cur), true)
	})
	if Paused() {
		t.Errorf("the refused realm call changed the pause flag")
	}
}

// ---- render --------------------------------------------------------------

func TestRenderEmpty(t *testing.T) {
	page := ""
	mustNotPanic(t, "rendering the dashboard", func() { page = Render("") })
	for _, want := range []string{
		"# weighhouse bank v2",
		"status:       OPEN",
		"WUSD in existence: 0.000000 WUSD",
		"(no open positions)",
	} {
		if !strings.Contains(page, want) {
			t.Errorf("dashboard missing %q", want)
		}
	}
}

func TestRenderHelpAndUnknownPath(t *testing.T) {
	help := ""
	mustNotPanic(t, "rendering help", func() { help = Render("help") })
	if !strings.Contains(help, "minimum collateral ratio is 200 percent") {
		t.Errorf("help is missing the collateral ratio")
	}

	unknown := ""
	mustNotPanic(t, "rendering an unknown path", func() { unknown = Render("nope") })
	if !strings.Contains(unknown, "unknown path: nope") {
		t.Errorf("unknown path was not named")
	}
}
