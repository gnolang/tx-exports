package quorumvault

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const baseUnix int64 = 1_800_000_000

func resetRealmState() {
	nextVaultID = 0
	nextProposalID = 0
	vaultsByID = avl.Tree{}
	proposalsByID = avl.Tree{}
	vaultProposalIndex = avl.Tree{}
	totalVaults = 0
	pausedVaults = 0
	totalProposals = 0
	totalExecutedProposals = 0
	totalVaultFunds = 0
	totalDepositedUgnot = 0
	totalExecutedUgnot = 0
}

func setTime(unixSec int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(unixSec, 0)
	testing.SetContext(ctx)
}

func creditDeposit(ugnot int64) {
	pkgAddr := chain.PackageAddress(realmPath)
	coins := chain.NewCoins(chain.NewCoin(Denom, ugnot))
	testing.IssueCoins(pkgAddr, coins)
	testing.SetOriginSend(coins)
}

func clearSend() {
	testing.SetOriginSend(nil)
}

func csvOf(addrs ...address) string {
	parts := make([]string, len(addrs))
	for i, a := range addrs {
		parts[i] = string(a)
	}
	return strings.Join(parts, ",")
}

func TestCreateVaultWithInitialDepositAndDepositTopUp(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_cv1")
	bob := testutils.TestAddress("bob_cv1")
	guard := testutils.TestAddress("guard_cv1")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(2_000_000)

	vid := CreateVault(cross(cur), "Core Treasury", csvOf(bob, alice), 2, 1_000_000, 3600, 60, 660, guard)
	uassert.Equal(t, uint64(1), vid)
	uassert.Equal(t, uint64(1), TotalVaults())
	uassert.Equal(t, int64(2_000_000), TotalVaultFunds())

	// Top up with Deposit from Bob.
	testing.SetRealm(testing.NewUserRealm(bob))
	creditDeposit(500_000)
	newBal := Deposit(cross(cur), vid)
	uassert.Equal(t, int64(2_500_000), newBal)
	uassert.Equal(t, int64(2_500_000), TotalVaultFunds())
	uassert.True(t, strings.Contains(GetStatsJSON(), `"solvent":true`))
}

func TestCreateVaultZeroInitialDepositThenDeposit(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_cv0")
	bob := testutils.TestAddress("bob_cv0")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	clearSend()
	vid := CreateVault(cross(cur), "Empty Init Vault", csvOf(alice, bob), 2, 1_000_000, 3600, 10, 100, "")
	uassert.Equal(t, uint64(1), vid)
	uassert.Equal(t, int64(0), TotalVaultFunds())

	creditDeposit(750_000)
	uassert.Equal(t, int64(750_000), Deposit(cross(cur), vid))
	uassert.Equal(t, int64(750_000), TotalVaultFunds())
}

func TestCreateVaultValidationRejectsInvalidParams(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_val")
	bob := testutils.TestAddress("bob_val")
	pkgAddr := chain.PackageAddress(realmPath)

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	clearSend()

	uassert.AbortsWithMessage(t, cur, "QuorumVault: vault name cannot be empty", func() {
		CreateVault(cross(cur), "   ", csvOf(alice, bob), 2, 1000, 60, 0, 60, "")
	})
	uassert.AbortsWithMessage(t, cur, "QuorumVault: vault name exceeds max length of 120 bytes", func() {
		CreateVault(cross(cur), strings.Repeat("X", 121), csvOf(alice, bob), 2, 1000, 60, 0, 60, "")
	})
	uassert.AbortsWithMessage(t, cur, "QuorumVault: duplicate signer address: "+string(alice), func() {
		CreateVault(cross(cur), "Dup", csvOf(alice, alice), 2, 1000, 60, 0, 60, "")
	})
	uassert.AbortsWithMessage(t, cur, "QuorumVault: threshold cannot exceed signer count", func() {
		CreateVault(cross(cur), "BadThresh", csvOf(alice, bob), 3, 1000, 60, 0, 60, "")
	})
	uassert.AbortsWithMessage(t, cur, "QuorumVault: epoch cap cannot be negative", func() {
		CreateVault(cross(cur), "NegCap", csvOf(alice, bob), 2, -1, 60, 0, 60, "")
	})
	uassert.AbortsWithMessage(t, cur, "QuorumVault: signer cannot be vault realm", func() {
		CreateVault(cross(cur), "RealmSigner", csvOf(alice, pkgAddr), 1, 1000, 60, 0, 60, "")
	})
	uassert.AbortsWithMessage(t, cur, "QuorumVault: guardian cannot be vault realm", func() {
		CreateVault(cross(cur), "RealmGuard", csvOf(alice, bob), 1, 1000, 60, 0, 60, pkgAddr)
	})
	uassert.AbortsWithMessage(t, cur, "QuorumVault: invalid guardian address", func() {
		CreateVault(cross(cur), "BadGuard", csvOf(alice, bob), 1, 1000, 60, 0, 60, address("bad_addr"))
	})
}

func TestAntiPhishingCodeRealmDepositAndPhantomSendRejected(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_phish")
	bob := testutils.TestAddress("bob_phish")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	clearSend()
	vid := CreateVault(cross(cur), "Solvent Vault", csvOf(alice, bob), 2, 1_000_000, 3600, 10, 100, "")

	// Code realm attempting CreateVault with OriginSend is blocked.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/phisher"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 500_000)))
	uassert.AbortsWithMessage(t, cur, "QuorumVault: only direct user call (maketx call) accepted for deposits", func() {
		CreateVault(cross(cur), "Evil", csvOf(alice, bob), 2, 1000, 60, 0, 60, "")
	})

	// Code realm attempting Deposit is blocked.
	uassert.AbortsWithMessage(t, cur, "QuorumVault: only direct user call (maketx call) accepted for deposits", func() {
		Deposit(cross(cur), vid)
	})

	// Direct EOA sending uncredited phantom coins caught by solvency guard.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 9_999_999_999)))
	uassert.AbortsWithMessage(t, cur, "QuorumVault: vault solvency check failed (deposit not credited)", func() {
		Deposit(cross(cur), vid)
	})

	// Wrong denom rejected.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("uatom", 1000)))
	uassert.AbortsWithMessage(t, cur, "QuorumVault: must send strictly positive ugnot (single denom)", func() {
		Deposit(cross(cur), vid)
	})
}

func TestFull2of3LifecycleWithValueScaledTimelock(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_life")
	bob := testutils.TestAddress("bob_life")
	carol := testutils.TestAddress("carol_life")
	vendor := testutils.TestAddress("vendor_life")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(5_000_000)
	// cap = 2,000,000, minDelay = 100, maxDelay = 1100 (span = 1000).
	vid := CreateVault(cross(cur), "Ops 2-of-3", csvOf(alice, bob, carol), 2, 2_000_000, 3600, 100, 1100, carol)

	clearSend()
	// Propose 1,000,000 (50% of cap) -> expected delay = 100 + 500 = 600s.
	pid := ProposeTransfer(cross(cur), vid, vendor, 1_000_000, "Audit milestone #1")
	uassert.Equal(t, uint64(1), pid)
	pJSON := GetProposalJSON(pid)
	uassert.True(t, strings.Contains(pJSON, `"status":"Pending"`))
	uassert.True(t, strings.Contains(pJSON, `"requiredDelaySec":600`))
	uassert.True(t, strings.Contains(pJSON, `"approvalCount":1`))

	// Cannot execute before quorum.
	uassert.AbortsWithMessage(t, cur, "QuorumVault: proposal has not reached quorum", func() {
		ExecuteProposal(cross(cur), pid)
	})

	// Bob approves at baseUnix + 50 -> quorum reached -> EarliestExecUnix = baseUnix + 650.
	setTime(baseUnix + 50)
	testing.SetRealm(testing.NewUserRealm(bob))
	cnt := ApproveProposal(cross(cur), pid)
	uassert.Equal(t, 2, cnt)
	pJSON2 := GetProposalJSON(pid)
	uassert.True(t, strings.Contains(pJSON2, `"status":"Queued"`))
	uassert.True(t, strings.Contains(pJSON2, `"earliestExecUnix":1800000650`))

	// Execute at baseUnix + 650 -> succeeds and transfers exact 1,000,000 ugnot!
	setTime(baseUnix + 650)
	ExecuteProposal(cross(cur), pid)

	uassert.Equal(t, int64(1_000_000), banker.NewReadonlyBanker().GetCoin(vendor, Denom))
	uassert.Equal(t, int64(4_000_000), TotalVaultFunds())
	uassert.True(t, strings.Contains(GetProposalJSON(pid), `"status":"Executed"`))
}

func Test1of2VaultImmediatelyQueuesUponPropose(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_1of2")
	bob := testutils.TestAddress("bob_1of2")
	dest := testutils.TestAddress("dest_1of2")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	vid := CreateVault(cross(cur), "Fast Hot Vault", csvOf(alice, bob), 1, 1_000_000, 3600, 30, 330, bob)

	clearSend()
	pid := ProposeTransfer(cross(cur), vid, dest, 500_000, "Urgent gas refill")
	// 1-of-2 immediately queues with delay = 30 + 150 = 180s.
	j := GetProposalJSON(pid)
	uassert.True(t, strings.Contains(j, `"status":"Queued"`))
	uassert.True(t, strings.Contains(j, `"requiredDelaySec":180`))

	setTime(baseUnix + 180)
	ExecuteProposal(cross(cur), pid)
	uassert.Equal(t, int64(500_000), banker.NewReadonlyBanker().GetCoin(dest, Denom))
}

func TestValueScaledTimelockSmallVsLargePayout(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_scale")
	dest := testutils.TestAddress("dest_scale")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(10_000_000)
	// cap = 4,000,000, minDelay = 10, maxDelay = 4010 (span = 4000s -> 1s per 1000 ugnot).
	vid := CreateVault(cross(cur), "Scaled Vault", csvOf(alice), 1, 4_000_000, 86400, 10, 4010, "")

	clearSend()
	// Small payout: 100,000 -> delay = 10 + 100 = 110s.
	pSmall := ProposeTransfer(cross(cur), vid, dest, 100_000, "Small ops")
	// Large payout: 3,900,000 -> delay = 10 + 3900 = 3910s.
	pLarge := ProposeTransfer(cross(cur), vid, dest, 3_900_000, "Large treasury move")

	// At t = +110s: small payout executes cleanly, large payout is still timelocked!
	setTime(baseUnix + 110)
	ExecuteProposal(cross(cur), pSmall)
	uassert.AbortsWithMessage(t, cur, "QuorumVault: timelock not yet elapsed", func() {
		ExecuteProposal(cross(cur), pLarge)
	})

	// At t = +3910s: large payout matures and executes!
	setTime(baseUnix + 3910)
	ExecuteProposal(cross(cur), pLarge)
	uassert.Equal(t, int64(4_000_000), banker.NewReadonlyBanker().GetCoin(dest, Denom))
}

func TestPrematureTimelockExecutionRejected(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_pre")
	bob := testutils.TestAddress("bob_pre")
	dest := testutils.TestAddress("dest_pre")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	vid := CreateVault(cross(cur), "Timelock Test", csvOf(alice, bob), 2, 1_000_000, 3600, 100, 100, "")

	clearSend()
	pid := ProposeTransfer(cross(cur), vid, dest, 200_000, "Wait full 100s")
	testing.SetRealm(testing.NewUserRealm(bob))
	ApproveProposal(cross(cur), pid)

	// 1 second early -> must abort.
	setTime(baseUnix + 99)
	uassert.AbortsWithMessage(t, cur, "QuorumVault: timelock not yet elapsed", func() {
		ExecuteProposal(cross(cur), pid)
	})

	// Exact boundary -> succeeds!
	setTime(baseUnix + 100)
	ExecuteProposal(cross(cur), pid)
	uassert.Equal(t, int64(200_000), banker.NewReadonlyBanker().GetCoin(dest, Denom))
}

func TestNonSignerProposeApproveRevokeRejected(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_ns")
	bob := testutils.TestAddress("bob_ns")
	mallory := testutils.TestAddress("mallory_ns")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	vid := CreateVault(cross(cur), "Signer Guard", csvOf(alice, bob), 2, 1_000_000, 3600, 10, 60, "")

	clearSend()
	pid := ProposeTransfer(cross(cur), vid, bob, 100_000, "Valid prop")

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "QuorumVault: only vault signer may propose transfer", func() {
		ProposeTransfer(cross(cur), vid, mallory, 100_000, "Attack")
	})
	uassert.AbortsWithMessage(t, cur, "QuorumVault: only vault signer may approve proposal", func() {
		ApproveProposal(cross(cur), pid)
	})
	uassert.AbortsWithMessage(t, cur, "QuorumVault: only vault signer may revoke approval", func() {
		RevokeApproval(cross(cur), pid)
	})
}

func TestDoubleApproveAndRevokeNonApproverRejected(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_da")
	bob := testutils.TestAddress("bob_da")
	carol := testutils.TestAddress("carol_da")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	vid := CreateVault(cross(cur), "Dup Guard", csvOf(alice, bob, carol), 2, 1_000_000, 3600, 10, 60, "")

	clearSend()
	pid := ProposeTransfer(cross(cur), vid, carol, 100_000, "No double vote")

	// Alice already approved via ProposeTransfer.
	uassert.AbortsWithMessage(t, cur, "QuorumVault: signer already approved proposal", func() {
		ApproveProposal(cross(cur), pid)
	})

	// Bob has not approved yet, so revoking must fail.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "QuorumVault: signer has not approved proposal", func() {
		RevokeApproval(cross(cur), pid)
	})
}

func TestRevokeDropsBelowQuorumAndResetsTimelock(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_rev")
	bob := testutils.TestAddress("bob_rev")
	dest := testutils.TestAddress("dest_rev")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	vid := CreateVault(cross(cur), "Revoke Vault", csvOf(alice, bob), 2, 1_000_000, 3600, 100, 100, "")

	clearSend()
	pid := ProposeTransfer(cross(cur), vid, dest, 250_000, "Revoke check")

	// Bob approves at t=0 -> queued for t=100.
	testing.SetRealm(testing.NewUserRealm(bob))
	ApproveProposal(cross(cur), pid)
	uassert.True(t, strings.Contains(GetProposalJSON(pid), `"status":"Queued"`))

	// At t=90, Bob revokes -> reverts to Pending and clears EarliestExecUnix!
	setTime(baseUnix + 90)
	rem := RevokeApproval(cross(cur), pid)
	uassert.Equal(t, 1, rem)
	uassert.True(t, strings.Contains(GetProposalJSON(pid), `"status":"Pending"`))
	uassert.True(t, strings.Contains(GetProposalJSON(pid), `"earliestExecUnix":0`))

	// Cannot execute at t=100 because quorum was lost.
	setTime(baseUnix + 100)
	uassert.AbortsWithMessage(t, cur, "QuorumVault: proposal has not reached quorum", func() {
		ExecuteProposal(cross(cur), pid)
	})

	// Bob re-approves at t=100 -> fresh 100s timelock until t=200 (cannot pre-age!).
	ApproveProposal(cross(cur), pid)
	setTime(baseUnix + 199)
	uassert.AbortsWithMessage(t, cur, "QuorumVault: timelock not yet elapsed", func() {
		ExecuteProposal(cross(cur), pid)
	})

	setTime(baseUnix + 200)
	ExecuteProposal(cross(cur), pid)
	uassert.Equal(t, int64(250_000), banker.NewReadonlyBanker().GetCoin(dest, Denom))
}

func TestRollingEpochCapEnforcedAcrossMultipleProposals(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_cap")
	dest := testutils.TestAddress("dest_cap")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(5_000_000)
	vid := CreateVault(cross(cur), "Capped Vault", csvOf(alice), 1, 1_000_000, 3600, 0, 0, "")

	clearSend()
	p1 := ProposeTransfer(cross(cur), vid, dest, 600_000, "Draw 1")
	p2 := ProposeTransfer(cross(cur), vid, dest, 400_000, "Draw 2")
	p3 := ProposeTransfer(cross(cur), vid, dest, 1, "Over-cap dust")

	ExecuteProposal(cross(cur), p1)
	ExecuteProposal(cross(cur), p2)

	uassert.AbortsWithMessage(t, cur, "QuorumVault: rolling epoch spending cap exceeded", func() {
		ExecuteProposal(cross(cur), p3)
	})
	uassert.Equal(t, int64(1_000_000), banker.NewReadonlyBanker().GetCoin(dest, Denom))
}

func TestRollingEpochCapBlocksBoundaryDoubleDrainAndAllowsRollover(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_roll")
	dest := testutils.TestAddress("dest_roll")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(5_000_000)
	vid := CreateVault(cross(cur), "Rolling Cap Vault", csvOf(alice), 1, 1_000_000, 3600, 0, 0, "")

	clearSend()
	// Spend 100% of cap 1s before epoch boundary.
	setTime(baseUnix + 3599)
	p1 := ProposeTransfer(cross(cur), vid, dest, 1_000_000, "Boundary drain #1")
	ExecuteProposal(cross(cur), p1)

	// 2s later across boundary (t = baseUnix + 3601): boundary double-drain is BLOCKED!
	setTime(baseUnix + 3601)
	p2 := ProposeTransfer(cross(cur), vid, dest, 500_000, "Boundary burst attempt")
	uassert.AbortsWithMessage(t, cur, "QuorumVault: rolling epoch spending cap exceeded", func() {
		ExecuteProposal(cross(cur), p2)
	})

	// Halfway through next window (t = baseUnix + 5400): 50% (500,000) has decayed and executes!
	setTime(baseUnix + 5400)
	ExecuteProposal(cross(cur), p2)
	uassert.Equal(t, int64(1_500_000), banker.NewReadonlyBanker().GetCoin(dest, Denom))

	// After full rolling clear (t = baseUnix + 14400): full 1,000,000 available again!
	setTime(baseUnix + 14400)
	p3 := ProposeTransfer(cross(cur), vid, dest, 1_000_000, "Fresh epoch draw")
	ExecuteProposal(cross(cur), p3)
	uassert.Equal(t, int64(2_500_000), banker.NewReadonlyBanker().GetCoin(dest, Denom))
}

func TestEmergencyPauseBlocksProposeAndExecute(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_pause")
	bob := testutils.TestAddress("bob_pause")
	guard := testutils.TestAddress("guard_pause")
	dest := testutils.TestAddress("dest_pause")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(2_000_000)
	vid := CreateVault(cross(cur), "Guarded Vault", csvOf(alice, bob), 2, 2_000_000, 3600, 10, 10, guard)

	clearSend()
	pid := ProposeTransfer(cross(cur), vid, dest, 500_000, "Queued transfer")
	testing.SetRealm(testing.NewUserRealm(bob))
	ApproveProposal(cross(cur), pid)

	// Timelock matures at t+10, but Guardian trips circuit breaker before execution!
	setTime(baseUnix + 15)
	testing.SetRealm(testing.NewUserRealm(guard))
	EmergencyPause(cross(cur), vid, "Suspected signer key compromise")
	uassert.Equal(t, uint64(1), PausedVaults())

	// Execution of ready proposal is BLOCKED while paused.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "QuorumVault: vault is paused", func() {
		ExecuteProposal(cross(cur), pid)
	})
	// Creating new proposals is also BLOCKED while paused.
	uassert.AbortsWithMessage(t, cur, "QuorumVault: vault is paused", func() {
		ProposeTransfer(cross(cur), vid, dest, 100_000, "Blocked new prop")
	})
}

func TestUnpauseByGuardianResumesExecution(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_unp")
	guard := testutils.TestAddress("guard_unp")
	dest := testutils.TestAddress("dest_unp")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	vid := CreateVault(cross(cur), "Pause Resume", csvOf(alice), 1, 1_000_000, 3600, 0, 0, guard)

	clearSend()
	pid := ProposeTransfer(cross(cur), vid, dest, 300_000, "Resume payout")

	testing.SetRealm(testing.NewUserRealm(guard))
	EmergencyPause(cross(cur), vid, "Drill")
	uassert.True(t, UnpauseVault(cross(cur), vid))
	uassert.Equal(t, uint64(0), PausedVaults())

	testing.SetRealm(testing.NewUserRealm(alice))
	ExecuteProposal(cross(cur), pid)
	uassert.Equal(t, int64(300_000), banker.NewReadonlyBanker().GetCoin(dest, Denom))
}

func TestUnpauseBySignerQuorumOverride(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_ov")
	bob := testutils.TestAddress("bob_ov")
	carol := testutils.TestAddress("carol_ov")
	guard := testutils.TestAddress("guard_ov")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	clearSend()
	vid := CreateVault(cross(cur), "Quorum Override", csvOf(alice, bob, carol), 2, 1_000_000, 3600, 0, 0, guard)

	testing.SetRealm(testing.NewUserRealm(guard))
	EmergencyPause(cross(cur), vid, "Guardian lost key")

	// First signer vote does not unpause yet.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.False(t, UnpauseVault(cross(cur), vid))
	uassert.Equal(t, uint64(1), PausedVaults())

	// Same signer voting twice is rejected.
	uassert.AbortsWithMessage(t, cur, "QuorumVault: signer already voted to unpause", func() {
		UnpauseVault(cross(cur), vid)
	})

	// Second signer reaches 2-of-3 quorum -> vault unpauses!
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.True(t, UnpauseVault(cross(cur), vid))
	uassert.Equal(t, uint64(0), PausedVaults())
}

func TestUnauthorizedPauseAndUnpauseRejected(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_up")
	guard := testutils.TestAddress("guard_up")
	mallory := testutils.TestAddress("mallory_up")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	clearSend()
	vid := CreateVault(cross(cur), "Auth Pause", csvOf(alice), 1, 1_000_000, 3600, 0, 0, guard)

	// Signer (non-guardian) cannot pause.
	uassert.AbortsWithMessage(t, cur, "QuorumVault: only guardian may emergency pause vault", func() {
		EmergencyPause(cross(cur), vid, "Not guardian")
	})
	// Unpausing active vault fails.
	testing.SetRealm(testing.NewUserRealm(guard))
	uassert.AbortsWithMessage(t, cur, "QuorumVault: vault is not paused", func() {
		UnpauseVault(cross(cur), vid)
	})

	// Pause once, then double-pause fails.
	EmergencyPause(cross(cur), vid, "Valid pause")
	uassert.AbortsWithMessage(t, cur, "QuorumVault: vault is already paused", func() {
		EmergencyPause(cross(cur), vid, "Again")
	})

	// Outsider cannot unpause.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "QuorumVault: only guardian or signer quorum may unpause vault", func() {
		UnpauseVault(cross(cur), vid)
	})
}

func TestCancelProposalByProposerAndByGuardian(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_can")
	bob := testutils.TestAddress("bob_can")
	guard := testutils.TestAddress("guard_can")
	dest := testutils.TestAddress("dest_can")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	vid := CreateVault(cross(cur), "Cancel Vault", csvOf(alice, bob), 2, 1_000_000, 3600, 10, 60, guard)

	clearSend()
	p1 := ProposeTransfer(cross(cur), vid, dest, 100_000, "Cancel by proposer")
	p2 := ProposeTransfer(cross(cur), vid, dest, 200_000, "Cancel by guardian")

	// Bob (non-proposer signer) cannot cancel Alice's proposal.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "QuorumVault: only proposer or guardian may cancel proposal", func() {
		CancelProposal(cross(cur), p1)
	})

	// Alice (proposer) cancels p1.
	testing.SetRealm(testing.NewUserRealm(alice))
	CancelProposal(cross(cur), p1)
	uassert.True(t, strings.Contains(GetProposalJSON(p1), `"status":"Canceled"`))

	// Guardian cancels p2.
	testing.SetRealm(testing.NewUserRealm(guard))
	CancelProposal(cross(cur), p2)
	uassert.True(t, strings.Contains(GetProposalJSON(p2), `"status":"Canceled"`))
}

func TestDoubleExecuteAndActionsOnCanceledOrExecutedRejected(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_de")
	bob := testutils.TestAddress("bob_de")
	dest := testutils.TestAddress("dest_de")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	vid := CreateVault(cross(cur), "Terminal States", csvOf(alice, bob), 1, 1_000_000, 3600, 0, 0, "")

	clearSend()
	pExec := ProposeTransfer(cross(cur), vid, dest, 100_000, "Execute once")
	ExecuteProposal(cross(cur), pExec)

	uassert.AbortsWithMessage(t, cur, "QuorumVault: proposal already executed", func() {
		ExecuteProposal(cross(cur), pExec)
	})
	uassert.AbortsWithMessage(t, cur, "QuorumVault: proposal already executed", func() {
		CancelProposal(cross(cur), pExec)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "QuorumVault: proposal already executed", func() {
		ApproveProposal(cross(cur), pExec)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	pCan := ProposeTransfer(cross(cur), vid, dest, 100_000, "Cancel once")
	CancelProposal(cross(cur), pCan)
	uassert.AbortsWithMessage(t, cur, "QuorumVault: proposal is canceled", func() {
		ExecuteProposal(cross(cur), pCan)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "QuorumVault: proposal is canceled", func() {
		ApproveProposal(cross(cur), pCan)
	})
}

func TestInsufficientVaultBalanceRejectedWithoutMutatingEpochCap(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_insuf")
	dest := testutils.TestAddress("dest_insuf")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(200_000)
	vid := CreateVault(cross(cur), "Low Balance", csvOf(alice), 1, 1_000_000, 3600, 0, 0, "")

	clearSend()
	pTooBig := ProposeTransfer(cross(cur), vid, dest, 500_000, "Exceeds balance")
	uassert.AbortsWithMessage(t, cur, "QuorumVault: insufficient vault balance", func() {
		ExecuteProposal(cross(cur), pTooBig)
	})

	// Epoch cap must remain untouched (0 spent) so a 200,000 transfer still works!
	uassert.True(t, strings.Contains(GetVaultJSON(vid), `"epochEffectiveSpentUgnot":0`))
	pFits := ProposeTransfer(cross(cur), vid, dest, 200_000, "Fits balance")
	ExecuteProposal(cross(cur), pFits)
	uassert.Equal(t, int64(200_000), banker.NewReadonlyBanker().GetCoin(dest, Denom))
	uassert.Equal(t, int64(0), TotalVaultFunds())
}

func TestMultiVaultIsolationAndExactSolvencyConservation(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_iso")
	bob := testutils.TestAddress("bob_iso")
	guard := testutils.TestAddress("guard_iso")
	dest := testutils.TestAddress("dest_iso")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	v1 := CreateVault(cross(cur), "Vault One", csvOf(alice), 1, 1_000_000, 3600, 0, 0, guard)

	testing.SetRealm(testing.NewUserRealm(bob))
	creditDeposit(2_000_000)
	v2 := CreateVault(cross(cur), "Vault Two", csvOf(bob), 1, 2_000_000, 3600, 0, 0, "")

	uassert.Equal(t, int64(3_000_000), TotalVaultFunds())

	// Pause Vault One — Vault Two must remain completely unaffected!
	testing.SetRealm(testing.NewUserRealm(guard))
	EmergencyPause(cross(cur), v1, "Vault One freeze")

	testing.SetRealm(testing.NewUserRealm(bob))
	clearSend()
	p2 := ProposeTransfer(cross(cur), v2, dest, 1_500_000, "Vault Two payout")
	ExecuteProposal(cross(cur), p2)

	uassert.Equal(t, int64(1_500_000), TotalVaultFunds())
	uassert.Equal(t, int64(1_500_000), banker.NewReadonlyBanker().GetCoin(dest, Denom))
	uassert.True(t, strings.Contains(GetStatsJSON(), `"solvent":true`))
}

func TestJSONGettersPaginationAndFiltering(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_json")
	dest := testutils.TestAddress("dest_json")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	v1 := CreateVault(cross(cur), `Treasury "Alpha"`, csvOf(alice), 1, 1_000_000, 3600, 10, 100, "")
	creditDeposit(2_000_000)
	v2 := CreateVault(cross(cur), "Treasury Beta", csvOf(alice), 1, 2_000_000, 3600, 10, 100, "")

	clearSend()
	ProposeTransfer(cross(cur), v1, dest, 100_000, "V1 Prop")
	ProposeTransfer(cross(cur), v2, dest, 200_000, "V2 Prop")

	uassert.True(t, strings.Contains(GetVaultJSON(v1), `"name":"Treasury \"Alpha\""`))
	// Newest-first vault pagination returns vault #2 at offset 0 limit 1.
	page0 := ListVaultsJSON(0, 1)
	uassert.True(t, strings.Contains(page0, `"id":2`))
	uassert.False(t, strings.Contains(page0, `"id":1`))

	// Vault-scoped proposal list returns only vault #1's proposal.
	v1Props := ListProposalsJSON(v1, 0, 10)
	uassert.True(t, strings.Contains(v1Props, `"memo":"V1 Prop"`))
	uassert.False(t, strings.Contains(v1Props, `"memo":"V2 Prop"`))

	// Global proposal list returns both.
	allProps := ListProposalsJSON(0, 0, 10)
	uassert.True(t, strings.Contains(allProps, `"memo":"V1 Prop"`))
	uassert.True(t, strings.Contains(allProps, `"memo":"V2 Prop"`))
}

func TestRenderAllGnowebRoutes(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_ren")
	bob := testutils.TestAddress("bob_ren")
	dest := testutils.TestAddress("dest_ren")

	emptyHome := Render("")
	uassert.True(t, strings.Contains(emptyHome, "QuorumVault"))
	uassert.True(t, strings.Contains(emptyHome, "No vaults deployed yet"))

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(2_500_000)
	vid := CreateVault(cross(cur), "Tavern DAO Safe", csvOf(alice, bob), 2, 1_000_000, 3600, 60, 660, bob)

	clearSend()
	pid := ProposeTransfer(cross(cur), vid, dest, 500_000, "Core infra bill")

	home := Render("")
	uassert.True(t, strings.Contains(home, "Tavern DAO Safe"))
	uassert.True(t, strings.Contains(home, "2.500000 GNOT"))
	uassert.True(t, strings.Contains(home, "$help&func=CreateVault"))

	vView := Render("vault/1")
	uassert.True(t, strings.Contains(vView, "Vault #1 — Tavern DAO Safe"))
	uassert.True(t, strings.Contains(vView, "Canonical Signers"))
	uassert.True(t, strings.Contains(vView, "$help&func=ProposeTransfer"))

	pView := Render("proposal/1")
	uassert.True(t, strings.Contains(pView, "Proposal #1 — Vault #1"))
	uassert.True(t, strings.Contains(pView, "Signer Approval Matrix"))
	uassert.True(t, strings.Contains(pView, "$help&func=ApproveProposal"))

	jView := Render("json")
	uassert.True(t, strings.Contains(jView, `"stats":`))
	uassert.True(t, strings.Contains(jView, `"vaults":[`))
	uassert.True(t, strings.Contains(jView, `"proposals":[`))

	uassert.True(t, strings.Contains(Render("vault/999"), "404"))
	uassert.True(t, strings.Contains(Render("proposal/999"), "404"))
	uassert.True(t, strings.Contains(Render("bad/route"), "404"))
	_ = pid
}

func TestMissingVaultAndProposalPanicsCleanly(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_miss")
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsWithMessage(t, cur, "QuorumVault: vault not found", func() {
		EmergencyPause(cross(cur), 99, "missing")
	})
	uassert.AbortsWithMessage(t, cur, "QuorumVault: proposal not found", func() {
		ExecuteProposal(cross(cur), 0)
	})
	uassert.PanicsWithMessage(t, cur, "QuorumVault: vault not found", func() {
		GetVaultJSON(42)
	})
	uassert.PanicsWithMessage(t, cur, "QuorumVault: proposal not found", func() {
		GetProposalJSON(42)
	})
}
