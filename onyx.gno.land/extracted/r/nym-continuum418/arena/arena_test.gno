package arena

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nt/grc20reg/v0"
	"gno.land/r/nym-continuum418/continuum"
)

func TestBootstrapArenaAndGRC20MarketEndToEnd(cur realm, t *testing.T) {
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

	// Verify BOTH EMBR and gnUSDC (6 decimals) are registered in grc20reg/v0.
	if TokenKey != "gno.land/r/nym-continuum418/arena.EMBR" || grc20reg.Get(TokenKey) == nil {
		t.Fatalf("expected EMBR registered under gno.land/r/nym-continuum418/arena.EMBR, got %q", TokenKey)
	}
	if USDCTokenKey != "gno.land/r/nym-continuum418/arena.gnUSDC" || grc20reg.Get(USDCTokenKey) == nil {
		t.Fatalf("expected gnUSDC registered under gno.land/r/nym-continuum418/arena.gnUSDC, got %q", USDCTokenKey)
	}
	if Token.GetDecimals() != 6 || USDCToken.GetDecimals() != 6 {
		t.Fatalf("expected 6 decimals on EMBR and gnUSDC, got %d and %d", Token.GetDecimals(), USDCToken.GetDecimals())
	}

	// Unauthorized caller cannot invoke BootstrapGRC20Market.
	attacker := testutils.TestAddress("non-admin")
	testing.SetRealm(testing.NewUserRealm(attacker))
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		BootstrapGRC20Market(cross(cur))
	})

	// Admin bootstraps Market #2 (EMBR/gnUSDC) and Vaults #4 & #5 with 0 token dust left at arenaAddr.
	testing.SetRealm(testing.NewUserRealm(deployer))
	mkt2 := BootstrapGRC20Market(cross(cur))
	if mkt2 != 2 || !IsGRC20Bootstrapped() || len(GRC20SeededVaults) != 2 {
		t.Fatalf("expected Market #2 with 2 seeded GRC20 vaults, got mkt=%d vaults=%d", mkt2, len(GRC20SeededVaults))
	}
	// Idempotency check.
	if BootstrapGRC20Market(cross(cur)) != 2 {
		t.Fatalf("expected BootstrapGRC20Market to be idempotent")
	}
	if BalanceOf(arenaAddr) != 0 || BalanceOfUSDC(arenaAddr) != 0 {
		t.Fatalf("expected 0 EMBR/gnUSDC dust at arenaAddr, got embr=%d usdc=%d", BalanceOf(arenaAddr), BalanceOfUSDC(arenaAddr))
	}

	// End-to-end pure GRC20/GRC20 trade on Market #2 using Faucet + FaucetUSDC.
	buyer := testutils.TestAddress("usdc-buyer")
	seller := testutils.TestAddress("embr-seller")
	continuumAddr := chain.PackageAddress("gno.land/r/nym-continuum418/continuum")

	testing.SetRealm(testing.NewUserRealm(buyer))
	if got := FaucetUSDC(cross(cur)); got != 10_000 || BalanceOfUSDC(buyer) != 10_000 {
		t.Fatalf("FaucetUSDC failed: got=%d bal=%d", got, BalanceOfUSDC(buyer))
	}
	TransferUSDC(cross(cur), seller, 200)
	if BalanceOfUSDC(seller) != 200 || BalanceOfUSDC(buyer) != 9_800 {
		t.Fatalf("TransferUSDC failed")
	}
	ApproveUSDC(cross(cur), continuumAddr, 1_200)
	continuum.SubmitBuyIntentGRC20(cross(cur), mkt2, 500, 2_400_000)

	testing.SetRealm(testing.NewUserRealm(seller))
	if got := Faucet(cross(cur)); got != 10_000 || BalanceOf(seller) != 10_000 {
		t.Fatalf("Faucet failed: got=%d bal=%d", got, BalanceOf(seller))
	}
	Approve(cross(cur), continuumAddr, 500)
	continuum.SubmitSellIntent(cross(cur), mkt2, 500, 1_600_000)

	res := continuum.ClearBatch(cross(cur), mkt2)
	if res.MatchedBase < 500 {
		t.Fatalf("expected >= 500 EMBR cleared on Market #2, got %d", res.MatchedBase)
	}
	if BalanceOf(buyer) != 500 {
		t.Fatalf("expected buyer received 500 EMBR, got %d", BalanceOf(buyer))
	}
	if BalanceOfUSDC(seller) <= 200 {
		t.Fatalf("expected seller earned gnUSDC proceeds, got %d", BalanceOfUSDC(seller))
	}

	// Verify cross-project Hypercycle cycle-canceling netting across the 3 LP desks.
	netRes := NetLPDeskCredits(cross(cur))
	if netRes.TotalCleared != 2_700 || netRes.ResidualAfter != 900 {
		t.Fatalf("unexpected NetLPDeskCredits result: %+v", netRes)
	}

	// Verify arena Render (escaped p\*, formatted price, :agent feed < 1800B) and Continuum Market #2 Render.
	out := Render("")
	if !strings.Contains(out, "Last Clearing p\\*:") || !strings.Contains(out, "`2.0000`") || !strings.Contains(out, "gnUSDC") {
		t.Fatalf("expected escaped p\\*, formatted price, and gnUSDC in arena Render, got: %s", out)
	}
	agentOut := Render("agent")
	if len(agentOut) == 0 || len(agentOut) >= 1800 {
		t.Fatalf("expected compact arena :agent feed < 1800 bytes, got %d", len(agentOut))
	}
	cAgent := continuum.Render("agent")
	if len(cAgent) == 0 || len(cAgent) >= 1800 {
		t.Fatalf("expected compact continuum :agent feed < 1800 bytes with 2 markets, got %d", len(cAgent))
	}
	cOut2 := continuum.Render("market/2")
	if !strings.Contains(cOut2, "data:image/svg+xml;base64,") || !strings.Contains(cOut2, "EMBR / gnUSDC") {
		t.Fatalf("continuum Market #2 render missing Base64 SVG or EMBR / gnUSDC header")
	}
}
