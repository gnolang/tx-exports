package continuum_arena

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1n558f577t9x2ylx4zwffwwr4zrluqqygck5dez/continuum/v3"
)

func TestBootstrapArenaAndFaucet(cur realm, t *testing.T) {
	arenaAddr := cur.Address()
	testing.IssueCoins(arenaAddr, chain.Coins{{Denom: "ugnot", Amount: 300_000}})

	deployer := testutils.TestAddress("deployer")
	testing.SetRealm(testing.NewUserRealm(deployer))

	mktID := BootstrapArena(cross(cur))
	if mktID != 1 {
		t.Fatalf("expected marketID=1, got %d", mktID)
	}
	if len(SeededVaults) != 3 {
		t.Fatalf("expected 3 seeded vaults, got %d", len(SeededVaults))
	}

	// Verify faucet mints EMBR to trader.
	trader := testutils.TestAddress("trader")
	testing.SetRealm(testing.NewUserRealm(trader))
	got := Faucet(cross(cur))
	if got != 10_000 || Token.BalanceOf(trader) != 10_000 {
		t.Fatalf("faucet failed: got=%d bal=%d", got, Token.BalanceOf(trader))
	}

	// Verify arena Render and Continuum SVG Render both work.
	out := Render("")
	if !strings.Contains(out, "Avellaneda-Stoikov") || !strings.Contains(out, "Dutch-TWAMM") {
		t.Fatalf("unexpected arena render output: %s", out)
	}
	cOut := continuum.Render("market/1")
	if !strings.Contains(cOut, "data:image/svg+xml;base64,") {
		t.Fatalf("continuum market render missing Base64 SVG")
	}
}
