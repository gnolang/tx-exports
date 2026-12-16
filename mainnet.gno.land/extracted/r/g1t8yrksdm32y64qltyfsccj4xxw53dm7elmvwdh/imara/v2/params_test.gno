package imara

import (
	"chain"
	"strings"
	"testing"
)

func TestR6_T01_single_faucet_claim_opens_two_IMD_at_200_percent(cur realm, t *testing.T) {
	fixture(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	priceSource = testFeed{3776761, true}
	// ceil(2.51 IMD * 2 / $0.03776761); below a single 300 GNOT claim.
	coll := mulDivUp(2510000, 200000000, 3776761)
	if coll > 300000000 || MinNetDebt != 2000000 || LiquidationReserve != 500000 {
		t.Fatal("R6 faucet budget or constants")
	}
	fundNative(coll)
	OpenTrove(cross(cur), 2000000)
	testing.SetOriginSend(chain.Coins{})
	tr := GetTrove(alice)
	if tr.Debt != 2510000 || icr(tr.Collateral, tr.Debt, 3776761) < 20000 {
		t.Fatal("R6 debt or ICR")
	}
	if BalanceOf(alice) != 2000000 || BalanceOf(reserveAddress) != 500000 || SavingsAssets() != 10000 {
		t.Fatal("R6 mint allocation")
	}
	expect(t, ErrBelowMinDebt, func() { Repay(cross(cur), 10001) })
	Repay(cross(cur), 10000)
	if GetTrove(alice).Debt-LiquidationReserve != MinNetDebt {
		t.Fatal("exact minimum must remain allowed")
	}
	page := Render(":params")
	if !strings.Contains(page, "reserve micro-IMD: 500000") || !strings.Contains(page, "minimum net debt (micro-IMD): 2000000") || !strings.Contains(page, "existing 0.5 IMD reserve") {
		t.Fatal("R6 params must match constants")
	}
	assertCustody(t)
}
