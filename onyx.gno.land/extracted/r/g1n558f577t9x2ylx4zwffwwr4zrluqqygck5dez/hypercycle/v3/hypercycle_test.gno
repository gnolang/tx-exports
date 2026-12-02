package hypercycle

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestSeedSettleAndRealUgnotReserveSettlement(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	self := cur.Address()

	// 1. Seed 5-party intersecting ring and verify $0-cash cycle netting.
	testing.SetRealm(testing.NewUserRealm(alice))
	n := SeedMultilateralGraph(cross(cur))
	if n != 6 {
		t.Fatalf("expected 6 seeded obligations, got %d", n)
	}
	res := SettleCycles(cross(cur))
	if res.TotalCleared != 36_000 || res.CompressionBps != 9113 {
		t.Fatalf("expected 36000 cleared (9113 bps), got %+v", res)
	}

	// 2. Real ugnot reserve deposit + bilateral obligation settled automatically from reserve!
	testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: 5000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	if bal := DepositReserve(cross(cur)); bal != 5000 {
		t.Fatalf("expected alice reserve=5000, got %d", bal)
	}
	PostObligation(cross(cur), bob, 2000, "Real ugnot invoice")
	SettleCycles(cross(cur))

	ro := banker.NewReadonlyBanker()
	if got := ro.GetCoin(bob, "ugnot"); got != 2000 {
		t.Fatalf("expected bob received 2000 real ugnot, got %d", got)
	}
	if got := ReserveOf(alice); got != 3000 {
		t.Fatalf("expected alice remaining reserve=3000, got %d", got)
	}

	// Verify withdraw of remaining reserve.
	WithdrawReserve(cross(cur), 3000)
	if got := ReserveOf(alice); got != 0 {
		t.Fatalf("expected alice reserve=0 after withdraw, got %d", got)
	}

	// Render check.
	out := Render("")
	if !strings.Contains(out, "data:image/svg+xml;base64,") || !strings.Contains(out, "Flash Bridges") {
		t.Fatalf("expected Base64 SVG and Flash Bridges section in Render")
	}
}
