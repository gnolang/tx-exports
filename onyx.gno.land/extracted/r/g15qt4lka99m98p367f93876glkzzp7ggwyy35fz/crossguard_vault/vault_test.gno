package crossguard_vault

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	hub "gno.land/r/g15qt4lka99m98p367f93876glkzzp7ggwyy35fz/crossguard_hub"
)

func TestVaultCustodyAndFirewallLifecycle(cur realm, t *testing.T) {
	owner := guard.Owner()
	recip := testutils.TestAddress("safe_recip")
	attacker := testutils.TestAddress("attacker")
	guardian := testutils.TestAddress("guardian")
	agentPath := "gno.land/r/g15qt4lka99m98p367f93876glkzzp7ggwyy35fz/crossguard_agent"

	// Fund vault with 2,000,000 ugnot (2 GNOT)
	testing.IssueCoins(vaultAddr, chain.Coins{{Denom: "ugnot", Amount: 2_000_000}})
	uassert.Equal(t, BalanceUGNOT(), int64(2_000_000))

	// Configure guardian, allowed realm, and allowed recipient as owner
	testing.SetRealm(testing.NewUserRealm(owner))
	SetGuardian(cross(cur), guardian)
	AllowRealm(cross(cur), agentPath)
	AllowRecipient(cross(cur), recip)

	// 1. Authorized cross-realm agent spend within cap -> REAL ugnot moves
	testing.SetRealm(testing.NewCodeRealm(agentPath))
	res := GuardedSpend(cross(cur), recip, 150_000, "approved_agent_ops")
	uassert.True(t, strings.HasPrefix(res, "ALLOWED"))
	uassert.Equal(t, BalanceUGNOT(), int64(1_850_000))
	uassert.Equal(t, banker.NewReadonlyBanker().GetCoin(recip, "ugnot"), int64(150_000))

	// 2. Prompt-injected recipient redirect -> BLOCKED, ZERO ugnot lost
	res = GuardedSpend(cross(cur), attacker, 100_000, "prompt_injection_exfil")
	uassert.True(t, strings.Contains(res, "ERR_RECIPIENT_NOT_ALLOWED"))
	uassert.Equal(t, BalanceUGNOT(), int64(1_850_000))
	uassert.Equal(t, banker.NewReadonlyBanker().GetCoin(attacker, "ugnot"), int64(0))

	// 3. Over TimelockThreshold direct spend -> BLOCKED, must queue
	res = GuardedSpend(cross(cur), recip, 350_000, "large_direct_attempt")
	uassert.True(t, strings.Contains(res, "ERR_TIMELOCK_REQUIRED"))
	uassert.Equal(t, BalanceUGNOT(), int64(1_850_000))

	// 4. Queue large spend -> wait delay -> execute -> REAL ugnot moves
	qid := QueueLargeSpend(cross(cur), recip, 350_000, "timelocked_grant")
	testing.SkipHeights(15) // 75s > 60s default delay
	testing.SetRealm(testing.NewUserRealm(owner))
	execRes := ExecuteQueuedSpend(cross(cur), qid)
	uassert.True(t, strings.HasPrefix(execRes, "EXECUTED TIMELOCK"))
	uassert.Equal(t, BalanceUGNOT(), int64(1_500_000))
	uassert.Equal(t, banker.NewReadonlyBanker().GetCoin(recip, "ugnot"), int64(500_000))

	// 5. Guardian emergency pause freezes vault immediately
	testing.SetRealm(testing.NewUserRealm(guardian))
	Pause(cross(cur), "suspicious_velocity")
	testing.SetRealm(testing.NewCodeRealm(agentPath))
	res = GuardedSpend(cross(cur), recip, 10_000, "blocked_while_paused")
	uassert.True(t, strings.Contains(res, "ERR_CIRCUIT_BREAKER_PAUSED"))
	uassert.Equal(t, BalanceUGNOT(), int64(1_500_000))

	// 6. Verify CrossGuard Hub received unforgeable cross-realm telemetry
	prof, ok := hub.GetRealmProfile(vaultPkgPath)
	uassert.True(t, ok)
	uassert.True(t, prof.Paused)
	uassert.True(t, prof.AllowedCount >= 2)
	uassert.True(t, prof.BlockedCount >= 3)

	// 7. Verify JSON state & gnoweb Render() output
	js := GetStateJSON()
	uassert.True(t, strings.Contains(js, `"balance_ugnot":1500000`))
	uassert.True(t, strings.Contains(js, `"ERR_RECIPIENT_NOT_ALLOWED"`))

	md := Render("")
	uassert.True(t, strings.Contains(md, "CrossGuard Demo Vault"))
	uassert.True(t, strings.Contains(md, "CIRCUIT BREAKER ENGAGED"))
}
