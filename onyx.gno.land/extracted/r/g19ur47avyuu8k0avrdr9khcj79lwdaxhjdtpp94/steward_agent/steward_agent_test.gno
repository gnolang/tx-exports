package steward_agent

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/g19ur47avyuu8k0avrdr9khcj79lwdaxhjdtpp94/steward/policy"
	"gno.land/r/g19ur47avyuu8k0avrdr9khcj79lwdaxhjdtpp94/steward"
)

const (
	adminAddr  = defaultAdmin
	guardAddr  = address("g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh")
	workerAddr = address("g1mtmrdmqfu0aryqfl4aw65n35haw2wdjkh5p4cp")
	otherAddr  = address("g16dverxg6s6vzha89k22c3zusx6sug5ycjyjq2j")
)

func TestInterrealmZeroCustodyBountyExecution(cur realm, t *testing.T) {
	testing.SetHeight(500)

	stewardAddr := chain.PackageAddress(stewardPkgPath)
	selfAddr := AgentAddress()

	// Verify agent holds 0 ugnot at start.
	rb := banker.NewReadonlyBanker()
	if got := rb.GetCoin(selfAddr, "ugnot"); got != 0 {
		t.Fatalf("expected agent to hold 0 ugnot, got %d", got)
	}

	// Owner creates a Steward vault funded with 3,000 ugnot and grants a Mandate
	// to steward_agent's realm address!
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	testing.IssueCoins(stewardAddr, chain.NewCoins(chain.NewCoin("ugnot", 3000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 3000)))
	vid := steward.CreateVault(cross(cur), "AgentOps Vault", guardAddr, 10)
	testing.SetOriginSend(nil)

	mid := steward.CreateMandate(
		cross(cur), vid, selfAddr, "Autonomous Bounty Mandate",
		500, 1200, 20, 4, 300, 1000,
		policy.DestAllowlist, workerAddr.String(), "",
		policy.SessionForbidden, 0, 0,
	)

	// Configure steward_agent to use (vid, mid).
	Configure(cross(cur), vid, mid)

	// Pre-flight QuotePayout checks.
	if q := QuotePayout(workerAddr, 250); !strings.Contains(q, `"action":"EXECUTE"`) {
		t.Fatalf("expected EXECUTE quote, got %s", q)
	}
	if q := QuotePayout(otherAddr, 250); !strings.Contains(q, `"action":"DENY"`) {
		t.Fatalf("expected DENY quote for non-allowlisted target, got %s", q)
	}

	// 1. Agent executes compliant bounty payout via cross(cur).
	beforeWorker := rb.GetCoin(workerAddr, "ugnot")
	pid0 := PayoutBounty(cross(cur), workerAddr, 250, "PR-142: policy tests")
	if pid0 != 0 {
		t.Fatalf("expected immediate payout (pid=0), got %d", pid0)
	}
	if rb.GetCoin(workerAddr, "ugnot") != beforeWorker+250 {
		t.Fatalf("worker did not receive 250 ugnot from Steward")
	}

	// 2. Agent submits larger payout > timelockThreshold (400 > 300) -> Steward queues it!
	pid1 := PayoutBounty(cross(cur), workerAddr, 400, "PR-143: audit fix")
	if pid1 == 0 {
		t.Fatalf("expected timelock proposal ID > 0")
	}

	// 3. Agent attempts payout to non-allowlisted address -> Steward rejects!
	if rec := revive(func() {
		PayoutBounty(cross(cur), otherAddr, 100, "unauthorized target")
	}); rec == nil {
		t.Fatalf("expected non-allowlisted payout to panic")
	}

	// 4. Unauthorized caller cannot drive PayoutBounty.
	testing.SetRealm(testing.NewUserRealm(otherAddr))
	if rec := revive(func() {
		PayoutBounty(cross(cur), workerAddr, 50, "spoofed caller")
	}); rec == nil {
		t.Fatalf("expected non-owner caller to panic")
	}

	// 5. Agent still holds 0 coins!
	if got := rb.GetCoin(selfAddr, "ugnot"); got != 0 {
		t.Fatalf("expected agent to still hold 0 ugnot, got %d", got)
	}

	// 6. Render output includes 0ugnot balance, VaultJSON, and payout history.
	out := Render("")
	if !strings.Contains(out, "0ugnot") || !strings.Contains(out, `PR\-142`) || !strings.Contains(out, "TIMELOCK") || !strings.Contains(out, "250 / 400 ugnot") {
		t.Fatalf("unexpected agent Render output: %s", out)
	}
}

func TestAgentConfigureAndOwnershipGuards(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(otherAddr))
	if rec := revive(func() { Configure(cross(cur), 1, 1) }); rec == nil {
		t.Fatalf("expected non-owner Configure to panic")
	}
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	if rec := revive(func() { Configure(cross(cur), 0, 1) }); rec == nil {
		t.Fatalf("expected zero vaultID Configure to panic")
	}
	if rec := revive(func() { PayoutBounty(cross(cur), workerAddr, 10, "") }); rec == nil {
		t.Fatalf("expected empty taskRef PayoutBounty to panic")
	}
}
