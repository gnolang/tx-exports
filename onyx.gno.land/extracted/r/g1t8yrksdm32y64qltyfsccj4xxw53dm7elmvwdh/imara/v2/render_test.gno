package imara

import (
	"chain"
	"strings"
	"testing"
)

func TestR4_custody_deficit_renders_warning_without_panic_or_wraparound(cur realm, t *testing.T) {
	fixture(cross(cur))
	totalCollateral = 123
	bank, assigned, dust := NativeCustody()
	if bank != 0 || assigned != 123 || dust != 0 {
		t.Fatal("deficit must not wrap into dust")
	}
	page := Render("")
	if !strings.Contains(page, "CUSTODY MISMATCH") || !strings.Contains(page, "deficit (ugnot): 123") {
		t.Fatal("missing deficit warning")
	}
	if totalCollateral != 123 {
		t.Fatal("render mutated accounting")
	}
	for _, path := range []string{":trove/invalid", ":troves/9223372036854775807", ":sp", ":savings", ":params"} {
		Render(path)
	}
}

func TestR4_unrepresentable_display_ratio_is_unavailable(cur realm, t *testing.T) {
	fixture(cross(cur))
	totalCollateral, totalDebt = maxAmount, 1
	priceSource = testFeed{OracleMaxPrice, true}
	if !strings.Contains(Render(""), "ratio outside display range") {
		t.Fatal("overflowing ratio must not panic")
	}
}

func TestR5_trove_shows_net_close_debt_against_owner_balance(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(100000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	// Viewing caller differs from owner: display must read the owner's balance.
	testing.SetRealm(testing.NewUserRealm(bob))
	page := Render(":trove/" + string(alice))
	for _, text := range []string{"IMD needed to close (micro-IMD): 20100000", "owner's IMD balance (micro-IMD): 20000000", "IMD shortfall to close (micro-IMD): 100000"} {
		if !strings.Contains(page, text) {
			t.Fatal("missing close balance comparison", text)
		}
	}
	page = Render(":trove/" + string(bob))
	if !strings.Contains(page, "IMD needed to close (micro-IMD): 0") {
		t.Fatal("missing trove underflow")
	}
}

func TestR5_close_amount_includes_pending_redistribution(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	fundNative(200000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	fundNative(40000000)
	OpenTrove(cross(cur), 20000000)
	testing.SetOriginSend(chain.Coins{})
	priceSource = testFeed{50000000, true}
	Liquidate(cross(cur), bob)
	if !strings.Contains(Render(":trove/"+string(alice)), "IMD needed to close (micro-IMD): 40700000") {
		t.Fatal("pending debt omitted from close requirement")
	}
	assertCustody(t)
}
