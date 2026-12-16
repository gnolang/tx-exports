package crossguard_agent

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	vault "gno.land/r/g15qt4lka99m98p367f93876glkzzp7ggwyy35fz/crossguard_vault"
)

func TestAgentBotCrossRealmRunawayBurstStopped(cur realm, t *testing.T) {
	recip := testutils.TestAddress("agent_target")
	attacker := testutils.TestAddress("evil_exfil")
	vaultAddr := vault.VaultAddress()

	// Fund vault with 3 GNOT (3,000,000 ugnot)
	testing.IssueCoins(vaultAddr, chain.Coins{{Denom: "ugnot", Amount: 3_000_000}})

	// Allow agentbot realm and safe recipient on vault as vault owner
	testing.SetRealm(testing.NewUserRealm(vault.Owner()))
	vault.AllowRealm(cross(cur), "gno.land/r/g15qt4lka99m98p367f93876glkzzp7ggwyy35fz/crossguard_agent")
	vault.AllowRecipient(cross(cur), recip)

	// 1. Prompt-injection attempt via AgentBot -> blocked by CrossGuard recipient allowlist
	testing.SetRealm(testing.NewUserRealm(agentOwner))
	v := ExecutePayout(cross(cur), attacker, 50_000, "prompt_injection_attack")
	uassert.True(t, strings.Contains(v, "ERR_RECIPIENT_NOT_ALLOWED"))
	uassert.Equal(t, banker.NewReadonlyBanker().GetCoin(attacker, "ugnot"), int64(0))

	// 2. Runaway AI agent fires 7 x 200,000 ugnot (= 1,400,000 ugnot > 1,000,000 hourly cap)!
	// CrossGuard must allow exactly 5 (1,000,000 ugnot) and STOP the last 2 mid-burst!
	summary := SimulateRunawayBurst(cross(cur), recip, 200_000, 7)
	uassert.True(t, strings.Contains(summary, "5 allowed, 2 blocked"))
	uassert.True(t, strings.Contains(summary, "ERR_WINDOW_BUDGET_EXCEEDED"))

	// Exact balance invariant: 3,000,000 - 1,000,000 = 2,000,000 ugnot untouched!
	uassert.Equal(t, vault.BalanceUGNOT(), int64(2_000_000))
	uassert.Equal(t, banker.NewReadonlyBanker().GetCoin(recip, "ugnot"), int64(1_000_000))

	// Render output check
	md := Render("")
	uassert.True(t, strings.Contains(md, "SimulateRunawayBurst"))
	uassert.True(t, strings.Contains(md, "5 allowed, 2 blocked"))
}
