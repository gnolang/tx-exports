package arena

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/nt/grc20reg/v0"
	"gno.land/r/nym-continuum001/continuum"
)

func TestBootstrapArenaRegApproveAndNetting(cur realm, t *testing.T) {
	arenaAddr := cur.Address()
	// Non-multiple of 3 (300,002 ugnot) verifies remainder goes to Vault #3 with 0 dust left behind!
	testing.IssueCoins(arenaAddr, chain.Coins{{Denom: "ugnot", Amount: 300_002}})

	deployer := testutils.TestAddress("deployer")
	testing.SetRealm(testing.NewUserRealm(deployer))

	mktID := BootstrapArena(cross(cur))
	if mktID != 1 {
		t.Fatalf("expected marketID=1, got %d", mktID)
	}
	if len(SeededVaults) != 3 {
		t.Fatalf("expected 3 seeded vaults, got %d", len(SeededVaults))
	}

	ro := banker.NewReadonlyBanker()
	if rem := ro.GetCoin(arenaAddr, "ugnot"); rem != 0 {
		t.Fatalf("expected 0 ugnot dust left at arenaAddr, got %d", rem)
	}
	_, _, _, _, q3, _ := continuum.GetVaultSnapshot(SeededVaults[2])
	if q3 != 100_002 {
		t.Fatalf("expected Vault #3 quote=100002 (including remainder), got %d", q3)
	}

	// Verify GRC20 system registry registration.
	if TokenKey == "" || grc20reg.Get(TokenKey) == nil {
		t.Fatalf("expected EMBR registered in grc20reg under %q", TokenKey)
	}

	// Verify Faucet, BalanceOf, and Approve enable trader SellIntent on Continuum.
	trader := testutils.TestAddress("trader")
	testing.SetRealm(testing.NewUserRealm(trader))
	got := Faucet(cross(cur))
	if got != 10_000 || BalanceOf(trader) != 10_000 {
		t.Fatalf("faucet failed: got=%d bal=%d", got, BalanceOf(trader))
	}

	continuumAddr := chain.PackageAddress("gno.land/r/nym-continuum001/continuum")
	Approve(cross(cur), continuumAddr, 500)
	if Token.Allowance(trader, continuumAddr) != 500 {
		t.Fatalf("expected allowance=500, got %d", Token.Allowance(trader, continuumAddr))
	}

	// Verify cross-project Hypercycle cycle-canceling netting across the 3 LP desks.
	netRes := NetLPDeskCredits(cross(cur))
	if netRes.TotalCleared != 2_700 || netRes.ResidualAfter != 900 {
		t.Fatalf("unexpected NetLPDeskCredits result: %+v", netRes)
	}

	// Verify arena Render (escaped p\*, formatted price, :agent feed) and Continuum SVG Render.
	out := Render("")
	if !strings.Contains(out, "Last Clearing p\\*:") || !strings.Contains(out, "`2.0000`") {
		t.Fatalf("expected escaped p\\* and formatted price in arena Render, got: %s", out)
	}
	agentOut := Render("agent")
	if len(agentOut) == 0 || len(agentOut) >= 1800 {
		t.Fatalf("expected compact arena :agent feed < 1800 bytes, got %d", len(agentOut))
	}
	cOut := continuum.Render("market/1")
	if !strings.Contains(cOut, "data:image/svg+xml;base64,") {
		t.Fatalf("continuum market render missing Base64 SVG")
	}
}
