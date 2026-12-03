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

const testPkgPath = "gno.land/r/g12xjgze5y95syz8upm56f70nfjv7hesvzwguew4/quorumvault"

func resetState() {
	vaults = avl.Tree{}
	proposals = avl.Tree{}
	streams = avl.Tree{}
	events = nil
	nextVaultID = 0
	nextProposalID = 0
	nextStreamID = 0
	nextEventID = 0
	totalStreamedUgnot = 0
}

func fundRealmAndCreate2of3Vault(cur realm, t *testing.T) (uint64, address, address, address, address) {
	pkgAddr := chain.PackageAddress(testPkgPath)
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	chloe := testutils.TestAddress("chloe")
	devon := testutils.TestAddress("devon")

	// Fund realm bank balance to mirror real deposit deliveries in GnoVM test context
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 50_000_000_000}})

	membersCsv := alice.String() + "," + bob.String() + "," + chloe.String()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 10_000_000_000}}) // 10,000 GNOT

	vaultID := CreateVault(
		cross(cur),
		"Core Ops Vault",
		"2-of-3 operational treasury",
		membersCsv,
		2,
		500_000_000, // 500 GNOT daily fast-spend limit
	)
	uassert.Equal(t, uint64(1), vaultID)
	return vaultID, alice, bob, chloe, devon
}

func TestCreateDepositAndTransferQuorum(cur realm, t *testing.T) {
	defer resetState()

	vaultID, alice, bob, _, devon := fundRealmAndCreate2of3Vault(cur, t)

	// Deposit additional 2,000 GNOT from Bob
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 2_000_000_000}})
	Deposit(cross(cur), vaultID)
	testing.SetOriginSend(chain.Coins{})

	v := mustGetVault(vaultID)
	uassert.Equal(t, int64(12_000_000_000), v.BalanceUgnot)

	// Alice proposes 3,000 GNOT transfer to Devon (1/2 approvals)
	testing.SetRealm(testing.NewUserRealm(alice))
	propID := ProposeTransfer(cross(cur), vaultID, "Audit Milestone", "Lump sum payout", devon, 3_000_000_000)
	uassert.Equal(t, uint64(1), propID)

	// Cannot execute with only 1/2 approvals
	uassert.AbortsWithMessage(t, cur, "quorum not reached", func() {
		ExecuteProposal(cross(cur), propID)
	})

	// Non-member Devon cannot approve
	testing.SetRealm(testing.NewUserRealm(devon))
	uassert.AbortsWithMessage(t, cur, "caller is not an active vault member", func() {
		ApproveProposal(cross(cur), propID)
	})

	// Alice cannot double-approve
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "already approved this proposal", func() {
		ApproveProposal(cross(cur), propID)
	})

	// Bob approves -> 2/2 quorum met -> Execute!
	testing.SetRealm(testing.NewUserRealm(bob))
	ApproveProposal(cross(cur), propID)
	ExecuteProposal(cross(cur), propID)

	uassert.Equal(t, int64(9_000_000_000), v.BalanceUgnot)

	b := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(3_000_000_000), int64(b.GetCoins(devon).AmountOf("ugnot")))

	// Cannot re-execute
	uassert.AbortsWithMessage(t, cur, "proposal already executed", func() {
		ExecuteProposal(cross(cur), propID)
	})
}

func TestDailyFastSpendAllowanceAndReset(cur realm, t *testing.T) {
	defer resetState()

	vaultID, alice, bob, _, devon := fundRealmAndCreate2of3Vault(cur, t)
	testing.SetOriginSend(chain.Coins{})

	// Spend 300 GNOT (within 500 GNOT daily allowance)
	testing.SetRealm(testing.NewUserRealm(alice))
	InstantSpend(cross(cur), vaultID, devon, 300_000_000, "Hosting bill")

	// Spending another 250 GNOT on the same UTC day exceeds 500 GNOT limit -> aborts!
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "exceeds remaining daily fast-spend allowance", func() {
		InstantSpend(cross(cur), vaultID, devon, 250_000_000, "Over limit")
	})

	// Simulate next UTC day by shifting LastSpendDay back 1 day
	v := mustGetVault(vaultID)
	v.LastSpendDay -= 1

	InstantSpend(cross(cur), vaultID, devon, 250_000_000, "Next day spend")
	uassert.Equal(t, int64(9_450_000_000), v.BalanceUgnot)
}

func TestPayrollStreamLifecycleCliffClaimAndCancel(cur realm, t *testing.T) {
	defer resetState()

	vaultID, alice, bob, _, devon := fundRealmAndCreate2of3Vault(cur, t)
	testing.SetOriginSend(chain.Coins{})

	// Propose 3,600 GNOT stream over 3,600s (1 GNOT/sec) with 600s cliff
	testing.SetRealm(testing.NewUserRealm(alice))
	propID := ProposeStream(
		cross(cur),
		vaultID,
		"Devon Retainer",
		"1 GNOT/sec stream",
		devon,
		3_600_000_000,
		0,
		600,
		3600,
		true,
	)

	testing.SetRealm(testing.NewUserRealm(bob))
	ApproveProposal(cross(cur), propID)
	ExecuteProposal(cross(cur), propID)

	v := mustGetVault(vaultID)
	uassert.Equal(t, int64(6_400_000_000), v.BalanceUgnot)
	uassert.Equal(t, int64(3_600_000_000), v.LockedStreamUgnot)

	s := mustGetStream(1)
	now := time.Now().Unix()

	// Before cliff (elapsed = 300s < 600s cliff): nothing claimable
	s.StartUnix = now - 300
	s.CliffUnix = s.StartUnix + 600
	s.EndUnix = s.StartUnix + 3600

	testing.SetRealm(testing.NewUserRealm(devon))
	uassert.AbortsWithMessage(t, cur, "no claimable ugnot accrued yet", func() {
		ClaimStream(cross(cur), 1)
	})

	// Past cliff: elapsed = 900s (25% of 3,600 GNOT = 900 GNOT vested)
	s.StartUnix = now - 900
	s.CliffUnix = s.StartUnix + 600
	s.EndUnix = s.StartUnix + 3600

	claimed := ClaimStream(cross(cur), 1)
	uassert.Equal(t, int64(900_000_000), claimed)
	uassert.Equal(t, int64(2_700_000_000), v.LockedStreamUgnot)

	// Advance to 1,800s elapsed (50% = 1,800 GNOT vested; 900 already claimed, 900 unpaid vested, 1,800 unvested)
	s.StartUnix = now - 1800
	s.CliffUnix = s.StartUnix + 600
	s.EndUnix = s.StartUnix + 3600

	// Vault signers cancel the stream via quorum
	testing.SetRealm(testing.NewUserRealm(alice))
	cancelPropID := ProposeCancelStream(cross(cur), vaultID, 1, "Contract ended at midpoint")
	testing.SetRealm(testing.NewUserRealm(bob))
	ApproveProposal(cross(cur), cancelPropID)
	ExecuteProposal(cross(cur), cancelPropID)

	// Conservation of funds:
	// - Vault liquid balance recovered 1,800 GNOT (6,400 + 1,800 = 8,200 GNOT)
	// - Locked escrow is now 0
	// - Devon received total 1,800 GNOT (900 claimed earlier + 900 settled on cancel)
	uassert.True(t, s.Cancelled)
	uassert.Equal(t, int64(8_200_000_000), v.BalanceUgnot)
	uassert.Equal(t, int64(0), v.LockedStreamUgnot)

	b := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(1_800_000_000), int64(b.GetCoins(devon).AmountOf("ugnot")))
}

func TestRevokeApprovalAndImmutableStreamGuard(cur realm, t *testing.T) {
	defer resetState()

	vaultID, alice, bob, _, devon := fundRealmAndCreate2of3Vault(cur, t)
	testing.SetOriginSend(chain.Coins{})

	// Alice proposes transfer -> Bob approves (2/2) -> Bob revokes (1/2) -> cannot execute!
	testing.SetRealm(testing.NewUserRealm(alice))
	propID := ProposeTransfer(cross(cur), vaultID, "Revocable Payout", "", devon, 500_000_000)

	testing.SetRealm(testing.NewUserRealm(bob))
	ApproveProposal(cross(cur), propID)
	RevokeApproval(cross(cur), propID)

	uassert.AbortsWithMessage(t, cur, "quorum not reached", func() {
		ExecuteProposal(cross(cur), propID)
	})

	// Immutable stream (cancelable = false) must reject cancellation proposals
	testing.SetRealm(testing.NewUserRealm(alice))
	immutablePropID := ProposeStream(cross(cur), vaultID, "Immutable Grant", "", devon, 1_000_000_000, 0, 0, 1000, false)
	testing.SetRealm(testing.NewUserRealm(bob))
	ApproveProposal(cross(cur), immutablePropID)
	ExecuteProposal(cross(cur), immutablePropID)

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "stream is non-cancelable", func() {
		ProposeCancelStream(cross(cur), vaultID, 1, "Attempt cancel immutable")
	})
}

func TestMultiVaultBalanceIsolation(cur realm, t *testing.T) {
	defer resetState()

	v1, alice, bob, _, devon := fundRealmAndCreate2of3Vault(cur, t)

	// Bob creates a separate 1-of-1 Vault #2 with only 100 GNOT
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 100_000_000}})
	v2 := CreateVault(cross(cur), "Bob Solo Pod", "", bob.String(), 1, 0)
	testing.SetOriginSend(chain.Coins{})
	uassert.Equal(t, uint64(2), v2)

	// Bob tries to spend 500 GNOT from Vault #2 (attempting to tap Vault #1's 10,000 GNOT in same Realm) -> MUST ABORT!
	p2 := ProposeTransfer(cross(cur), v2, "Overdraw Attempt", "", devon, 500_000_000)
	uassert.AbortsWithMessage(t, cur, "insufficient liquid vault balance", func() {
		ExecuteProposal(cross(cur), p2)
	})

	// Vault #1's 10,000 GNOT remains completely untouched
	_ = alice
	uassert.Equal(t, int64(10_000_000_000), mustGetVault(v1).BalanceUgnot)
}

func TestGovernanceRemovesStaleSignerVoteAndOverflowMath(cur realm, t *testing.T) {
	defer resetState()

	vaultID, alice, bob, chloe, devon := fundRealmAndCreate2of3Vault(cur, t)
	testing.SetOriginSend(chain.Coins{})

	// Chloe proposes a transfer (1/2 approvals from Chloe)
	testing.SetRealm(testing.NewUserRealm(chloe))
	transferPropID := ProposeTransfer(cross(cur), vaultID, "Chloe Proposal", "", devon, 100_000_000)

	// Alice & Bob pass a governance update removing Chloe -> new 2-of-2 vault (Alice, Bob)
	newCsv := alice.String() + "," + bob.String()
	testing.SetRealm(testing.NewUserRealm(alice))
	govPropID := ProposePolicyUpdate(cross(cur), vaultID, "Rotate Signers", "Remove Chloe", newCsv, 2, 100_000_000)
	testing.SetRealm(testing.NewUserRealm(bob))
	ApproveProposal(cross(cur), govPropID)
	ExecuteProposal(cross(cur), govPropID)

	// Now Alice approves Chloe's old proposal -> raw approvals = [Chloe, Alice],
	// MUST NOT execute because Chloe is no longer a member (active approvals = 1 < 2)!
	testing.SetRealm(testing.NewUserRealm(alice))
	ApproveProposal(cross(cur), transferPropID)
	uassert.AbortsWithMessage(t, cur, "quorum not reached", func() {
		ExecuteProposal(cross(cur), transferPropID)
	})

	// Test huge multi-billion GNOT 10-year stream math without int64 overflow:
	// 5,000,000,000 GNOT = 5_000_000_000_000_000 ugnot over 315,360,000s (10 years), at 50% elapsed
	total := int64(5_000_000_000_000_000)
	duration := int64(315_360_000)
	half := duration / 2
	vested := mulDivFloor(total, half, duration)
	uassert.Equal(t, int64(2_500_000_000_000_000), vested)

	// Verify JSON query & gnoweb Render outputs
	jsonOut := GetStateJSON()
	uassert.True(t, strings.Contains(jsonOut, `"Core Ops Vault"`))
	mdOut := Render("")
	uassert.True(t, strings.Contains(mdOut, "QuorumVault"))
	vaultMd := Render("vault/1")
	uassert.True(t, strings.Contains(vaultMd, "Authorized Co-Signers"))
}
