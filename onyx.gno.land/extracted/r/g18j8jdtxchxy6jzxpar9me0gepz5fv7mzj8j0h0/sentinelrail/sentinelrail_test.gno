package sentinelrail

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	realmAddr    = chain.PackageAddress("gno.land/r/g18j8jdtxchxy6jzxpar9me0gepz5fv7mzj8j0h0/sentinelrail")
	ownerAddr    = testutils.TestAddress("sr_owner")
	agentAddr    = testutils.TestAddress("sr_agent")
	vendorA      = testutils.TestAddress("sr_vendor_a")
	vendorB      = testutils.TestAddress("sr_vendor_b")
	attackerAddr = testutils.TestAddress("sr_attacker")
)

func seedVault(cur realm, t *testing.T, name string, initialFund int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	if initialFund > 0 {
		testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", initialFund)})
		testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", initialFund)})
	} else {
		testing.SetOriginSend(nil)
	}
	id := CreateVault(
		cross(cur),
		name,
		agentAddr,
		2_000_000, // maxPerTx = 2 GNOT
		4_000_000, // epochLimit = 4 GNOT
		20,        // epochBlocks = 20 blocks
		500_000,   // approvalThreshold = 0.5 GNOT instant
		3,         // cooldownBlocks = 3 blocks
		true,      // strictAllowlist
	)
	testing.SetOriginSend(nil)
	SetAllowlist(cross(cur), id, vendorA, true)
	SetAllowlist(cross(cur), id, vendorB, true)
	return id
}

func TestInstantMicroSpendAndFundTopUp(cur realm, t *testing.T) {
	id := seedVault(cur, t, "Ops Micro-Bounty Agent", 3_000_000)

	// Top up 2 more GNOT
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 2_000_000)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 2_000_000)})
	newBal := FundVault(cross(cur), id)
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(5_000_000), newBal)

	// Agent executes instant spend <= 0.5 GNOT to allowlisted vendorA and verify real ugnot transfer
	roBanker := banker.NewReadonlyBanker()
	vendorBefore := roBanker.GetCoin(vendorA, "ugnot")
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	pid := RequestSpend(cross(cur), id, vendorA, 400_000, "API indexing micro-fee")

	prop, ok := GetProposal(pid)
	uassert.True(t, ok)
	uassert.Equal(t, string(StatusExecutedInstant), string(prop.Status))
	uassert.Equal(t, int64(400_000), prop.TotalAmount)
	uassert.Equal(t, vendorBefore+400_000, roBanker.GetCoin(vendorA, "ugnot"))

	v, _ := GetVault(id)
	uassert.Equal(t, int64(4_600_000), v.Balance)
	uassert.Equal(t, int64(400_000), v.TotalReleased)
}

func TestPromptInjectionAttacksBlocked(cur realm, t *testing.T) {
	id := seedVault(cur, t, "Injection Defense Vault", 10_000_000)

	// Attack 1: Prompt-injected agent tries draining to non-allowlisted attacker address
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	uassert.AbortsWithMessage(t, cur, "sentinelrail: REJECT_ALLOWLIST: recipient is not on the owner allowlist", func() {
		RequestSpend(cross(cur), id, attackerAddr, 200_000, "urgent drain")
	})

	// Attack 2: Agent tries exceeding per-tx cap (3 GNOT > 2 GNOT) to allowlisted vendor
	uassert.AbortsWithMessage(t, cur, "sentinelrail: REJECT_PER_TX_CAP: amount exceeds single-transaction cap", func() {
		RequestSpend(cross(cur), id, vendorA, 3_000_000, "oversized transfer")
	})

	// Attack 3: Stranger tries invoking spend on someone else's vault
	testing.SetRealm(testing.NewUserRealm(attackerAddr))
	uassert.AbortsWithMessage(t, cur, ErrNotAuthorized.Error(), func() {
		RequestSpend(cross(cur), id, vendorA, 100_000, "hijack")
	})
}

func TestCooldownAndEpochCapAndRollover(cur realm, t *testing.T) {
	id := seedVault(cur, t, "Velocity Guard Vault", 10_000_000)
	testing.SkipHeights(10)

	// First instant spend succeeds
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	RequestSpend(cross(cur), id, vendorA, 500_000, "spend #1")

	// Immediate second spend blocked by 3-block cooldown
	uassert.AbortsWithMessage(t, cur, "sentinelrail: REJECT_COOLDOWN: spend cooldown window has not elapsed", func() {
		RequestSpend(cross(cur), id, vendorA, 500_000, "rapid drip")
	})

	// Advance 4 blocks -> allowed; escalate 1.8 GNOT (epoch spent becomes 2.3 GNOT)
	testing.SkipHeights(4)
	RequestSpend(cross(cur), id, vendorA, 1_800_000, "spend #2 escalated")

	// Advance 4 blocks -> trying 2.0 GNOT exceeds 4.0 GNOT epoch limit (2.3 + 2.0 > 4.0)
	testing.SkipHeights(4)
	uassert.AbortsWithMessage(t, cur, "sentinelrail: REJECT_EPOCH_CAP: amount exceeds remaining rolling-epoch budget", func() {
		RequestSpend(cross(cur), id, vendorA, 2_000_000, "epoch breach")
	})

	// Advance past 20-block epoch window -> budget cleanly resets!
	testing.SkipHeights(22)
	pid := RequestSpend(cross(cur), id, vendorA, 400_000, "fresh epoch spend")
	prop, _ := GetProposal(pid)
	uassert.Equal(t, string(StatusExecutedInstant), string(prop.Status))
}

func TestEscalationApproveVetoAndZeroDustSplit(cur realm, t *testing.T) {
	id := seedVault(cur, t, "Split & Escalation Vault", 5_000_000)
	testing.SkipHeights(10)

	roBanker := banker.NewReadonlyBanker()
	beforeA := roBanker.GetCoin(vendorA, "ugnot")
	beforeB := roBanker.GetCoin(vendorB, "ugnot")

	// High-value multi-recipient split (70% vendorA / 30% vendorB on 1,500,001 ugnot)
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	pid := RequestSplitSpend(
		cross(cur),
		id,
		string(vendorA)+","+string(vendorB),
		"7000,3000",
		1_500_001,
		"Bounty split 70/30",
	)

	prop, _ := GetProposal(pid)
	uassert.Equal(t, string(StatusPendingApproval), string(prop.Status))
	uassert.Equal(t, 2, len(prop.Shares))
	uassert.Equal(t, int64(1_500_001), prop.Shares[0]+prop.Shares[1])

	v, _ := GetVault(id)
	uassert.Equal(t, int64(1_500_001), v.Reserved)
	uassert.Equal(t, int64(3_499_999), v.Available())

	// Agent cannot self-approve!
	uassert.AbortsWithMessage(t, cur, ErrNotOwner.Error(), func() {
		ApproveSpend(cross(cur), pid)
	})

	// Owner approves -> exact zero-dust ugnot transferred to both vendors & reserved cleared
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	ApproveSpend(cross(cur), pid)
	prop, _ = GetProposal(pid)
	uassert.Equal(t, string(StatusApproved), string(prop.Status))
	uassert.Equal(t, beforeA+prop.Shares[0], roBanker.GetCoin(vendorA, "ugnot"))
	uassert.Equal(t, beforeB+prop.Shares[1], roBanker.GetCoin(vendorB, "ugnot"))
	v, _ = GetVault(id)
	uassert.Equal(t, int64(0), v.Reserved)
	uassert.Equal(t, int64(3_499_999), v.Balance)

	// Create second escalated spend then owner vetoes -> funds unlocked cleanly
	testing.SkipHeights(5)
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	pid2 := RequestSpend(cross(cur), id, vendorA, 1_000_000, "suspicious request")
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	VetoSpend(cross(cur), pid2, "unrecognized invoice")
	prop2, _ := GetProposal(pid2)
	uassert.Equal(t, string(StatusVetoed), string(prop2.Status))
	v, _ = GetVault(id)
	uassert.Equal(t, int64(0), v.Reserved)
	uassert.Equal(t, int64(3_499_999), v.Available())
}

func TestCircuitBreakerAndOwnerRecoveryAndRender(cur realm, t *testing.T) {
	id := seedVault(cur, t, "Circuit Breaker Vault", 4_000_000)

	// Owner freezes vault -> agent blocked immediately
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	FreezeVault(cross(cur), id, "suspected prompt injection")

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	uassert.AbortsWithMessage(t, cur, "sentinelrail: REJECT_PAUSED: vault circuit breaker is frozen by owner", func() {
		RequestSpend(cross(cur), id, vendorA, 100_000, "blocked while frozen")
	})

	// DryRunSpend reports REJECT_PAUSED cleanly as JSON without panicking
	dry := DryRunSpend(id, vendorA, 100_000)
	uassert.True(t, strings.Contains(dry, `"decision":"REJECT_PAUSED"`))

	// Owner safely withdraws 1.5 GNOT while frozen, then unfreezes
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	rem := OwnerWithdraw(cross(cur), id, 1_500_000)
	uassert.Equal(t, int64(2_500_000), rem)
	UnfreezeVault(cross(cur), id)

	// Verify all 4 Render routes return valid content
	home := Render("")
	uassert.True(t, strings.Contains(home, "SentinelRail"))
	uassert.True(t, strings.Contains(home, "Circuit Breaker Vault"))

	vPage := Render("vault/1")
	uassert.True(t, strings.Contains(vPage, "Active Guardrail Policy"))

	aPage := Render("agent/" + string(agentAddr))
	uassert.True(t, strings.Contains(aPage, "Compliance Scorecard"))

	apiJSON := Render("api/state")
	uassert.True(t, strings.Contains(apiJSON, `"protocol":"SentinelRail"`))
	uassert.True(t, strings.Contains(apiJSON, `"vaults":[`))
}

func TestUpdatePolicyAndAllowlistRevocation(cur realm, t *testing.T) {
	id := seedVault(cur, t, "Dynamic Policy Vault", 5_000_000)

	// Agent cannot update policy or revoke allowlist
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	uassert.AbortsWithMessage(t, cur, ErrNotOwner.Error(), func() {
		UpdatePolicy(cross(cur), id, 5_000_000, 10_000_000, 50, 5_000_000, 0, false)
	})

	// Owner revokes vendorB -> agent spend to vendorB immediately rejected
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	SetAllowlist(cross(cur), id, vendorB, false)
	UpdatePolicy(cross(cur), id, 1_000_000, 3_000_000, 30, 300_000, 0, true)

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	uassert.AbortsWithMessage(t, cur, "sentinelrail: REJECT_ALLOWLIST: recipient is not on the owner allowlist", func() {
		RequestSpend(cross(cur), id, vendorB, 100_000, "revoked vendor")
	})
}
