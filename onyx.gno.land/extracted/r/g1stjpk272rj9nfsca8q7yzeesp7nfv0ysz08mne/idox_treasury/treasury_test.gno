package idox_treasury

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

func trySweep(cur realm) bool {
	return revive(func() {
		Sweep(cross(cur))
	}) != nil
}

func TestTreasurySweepAndGuardrails(cur realm, t *testing.T) {
	poolAddr := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	lpAddr := address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	agentAddr := address("g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne")

	// Configure 50% credit pool, 30% $IDOX LP, 20% agent gas
	testing.SetRealm(testing.NewUserRealm(admin))
	SetSplits(
		cross(cur),
		"credit_pool,idox_lp,agent_gas",
		poolAddr.String()+","+lpAddr.String()+","+agentAddr.String(),
		"5000,3000,2000",
	)

	// Simulate passive x402 MsgSend inflows (10 GNOT)
	testing.IssueCoins(cur.Address(), chain.Coins{chain.NewCoin("ugnot", 10_000_000)})

	// Permissionless sweep triggered by any external caller
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	swept := Sweep(cross(cur))
	if swept != 10_000_000 {
		t.Fatalf("expected 10000000 swept, got %d", swept)
	}

	ro := banker.NewReadonlyBanker()
	if got := ro.GetCoin(poolAddr, "ugnot"); got != 5_000_000 {
		t.Fatalf("pool expected 5000000, got %d", got)
	}
	if got := ro.GetCoin(lpAddr, "ugnot"); got != 3_000_000 {
		t.Fatalf("lp expected 3000000, got %d", got)
	}
	if got := ro.GetCoin(agentAddr, "ugnot"); got != 2_000_000 {
		t.Fatalf("agent expected 2000000, got %d", got)
	}

	// Verify pause kill-switch blocks sweeps
	testing.SetRealm(testing.NewUserRealm(admin))
	SetPaused(cross(cur), true)
	testing.IssueCoins(cur.Address(), chain.Coins{chain.NewCoin("ugnot", 2_000_000)})
	if !trySweep(cur) {
		t.Fatal("expected panic when treasury is paused")
	}

	// Verify JSON state route
	t.Logf("Deterministic PayTo (-pay-to) address: %s", cur.Address())
	out := Render("json/state")
	if !strings.Contains(out, `"total_swept_ugnot":10000000`) || !strings.Contains(out, `"paused":true`) {
		t.Fatalf("unexpected json/state: %s", out)
	}
}
