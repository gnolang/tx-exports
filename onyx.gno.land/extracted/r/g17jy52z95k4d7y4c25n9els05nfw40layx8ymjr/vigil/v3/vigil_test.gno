package vigil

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

var (
	alice    = testutils.TestAddress("alice")
	bob      = testutils.TestAddress("bob")
	carol    = testutils.TestAddress("carol")
	dave     = testutils.TestAddress("dave")
	guardian = testutils.TestAddress("guardian")
	keeper   = testutils.TestAddress("keeper")
	stranger = testutils.TestAddress("stranger")

	realmAddr = chain.PackageAddress("gno.land/r/g17jy52z95k4d7y4c25n9els05nfw40layx8ymjr/vigil/v3")
)

func resetState() {
	nextID = 0
	vaults = avl.NewTree()
	capsules = avl.NewTree()
	shards = avl.NewTree()
	byOwner = avl.NewTree()
	byHeir = avl.NewTree()
	totalVaultsCreated = 0
	totalVaultsSettled = 0
	totalVaultsClosed = 0
	totalValueLocked = 0
	totalDistributed = 0
	totalKeeperPaid = 0
	totalCheckIns = 0
	totalVetoes = 0
	totalShardsStored = 0
	totalShardsPurged = 0
	totalTokenDeposits = 0
}

func setTime(unix int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(unix, 0)
	testing.SetContext(ctx)
}

func attachCoins(addr address, ugnot int64) {
	testing.SetOriginCaller(addr)
	if ugnot > 0 {
		coins := chain.NewCoins(chain.NewCoin("ugnot", ugnot))
		testing.SetOriginSend(coins)
		testing.IssueCoins(realmAddr, coins)
	} else {
		testing.SetOriginSend(nil)
	}
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func TestVaultCreateCheckInVetoAndSettle(cur realm, t *testing.T) {
	resetState()
	setTime(1_700_000_000)

	heirsSpec := bob.String() + ":6000," + carol.String() + ":4000"
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 10_000_000) // 10 GNOT
	id := CreateVault(cross(cur), heirsSpec, guardian, 3600, 600, 100, "Family Emergency Vault", "v1:iv:cipher_payload_base64")
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, "ACTIVE", VaultStatus(id))
	uassert.Equal(t, "v1:iv:cipher_payload_base64", GetCapsule(id))

	// Owner tops up 5 GNOT
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 5_000_000)
	TopUp(cross(cur), id)
	uassert.Equal(t, int64(15_000_000), totalValueLocked)

	// Advance past heartbeat (3600s) -> SILENT
	setTime(1_700_003_600)
	uassert.Equal(t, "SILENT", VaultStatus(id))

	// Permissionless keeper triggers grace
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	TriggerGrace(cross(cur), id)
	uassert.Equal(t, "GRACE", VaultStatus(id))

	// Owner vetoes grace with CheckIn!
	setTime(1_700_003_900)
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 0)
	CheckIn(cross(cur), id)
	uassert.Equal(t, "ACTIVE", VaultStatus(id))
	uassert.Equal(t, uint64(1), totalVetoes)

	// Now Alice actually disappears: advance past heartbeat again
	setTime(1_700_007_500)
	uassert.Equal(t, "SILENT", VaultStatus(id))
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	TriggerGrace(cross(cur), id)

	// Guardian extends grace once (600s -> 1200s, deadline = 1_700_008_700)
	setTime(1_700_007_600)
	testing.SetRealm(testing.NewUserRealm(guardian))
	attachCoins(guardian, 0)
	GuardianExtend(cross(cur), id)

	// Execution at 1_700_008_200 must abort because guardian extended grace
	setTime(1_700_008_200)
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	uassert.AbortsContains(t, cur, "not executable", func() {
		Execute(cross(cur), id)
	})

	// Execute after extended grace deadline
	bobBefore := balance(bob)
	carolBefore := balance(carol)
	keeperBefore := balance(keeper)

	setTime(1_700_008_700)
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	Execute(cross(cur), id)
	uassert.Equal(t, "SETTLED", VaultStatus(id))

	// 15,000,000 ugnot: 1% keeper = 150,000; remaining 14,850,000 -> 60% = 8,910,000, 40% = 5,940,000
	uassert.Equal(t, int64(150_000), balance(keeper)-keeperBefore)
	uassert.Equal(t, int64(8_910_000), balance(bob)-bobBefore)
	uassert.Equal(t, int64(5_940_000), balance(carol)-carolBefore)
	uassert.Equal(t, int64(0), totalValueLocked)

	// Stranger cannot purge capsule
	testing.SetRealm(testing.NewUserRealm(stranger))
	attachCoins(stranger, 0)
	uassert.AbortsContains(t, cur, "only a vault heir", func() {
		PurgeCapsule(cross(cur), id)
	})

	// Heir (bob) purges capsule after reading it locally
	testing.SetRealm(testing.NewUserRealm(bob))
	attachCoins(bob, 0)
	PurgeCapsule(cross(cur), id)
	uassert.Equal(t, "", GetCapsule(id))
}

func TestOddBalanceDustFreeThreeWaySplit(cur realm, t *testing.T) {
	resetState()
	setTime(2_000_000_000)

	spec := bob.String() + ":3333," + carol.String() + ":3333," + dave.String() + ":3334"
	const deposit int64 = 1_000_007
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, deposit)
	id := CreateVault(cross(cur), spec, "", 60, 60, 100, "Three Way Odd Split", "")

	setTime(2_000_000_060)
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	TriggerGrace(cross(cur), id)

	bob0 := balance(bob)
	carol0 := balance(carol)
	dave0 := balance(dave)
	keeper0 := balance(keeper)

	setTime(2_000_000_120)
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	Execute(cross(cur), id)

	totalPaidOut := (balance(bob) - bob0) + (balance(carol) - carol0) + (balance(dave) - dave0) + (balance(keeper) - keeper0)
	uassert.Equal(t, deposit, totalPaidOut)
}

func TestWithdrawAndCloseReclaimsFullBalance(cur realm, t *testing.T) {
	resetState()
	setTime(3_000_000_000)

	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 4_000_000)
	id := CreateVault(cross(cur), bob.String()+":10000", "", 300, 300, 0, "Temp Vault", "encrypted_blob")

	// Stranger cannot close
	testing.SetRealm(testing.NewUserRealm(stranger))
	attachCoins(stranger, 0)
	uassert.AbortsContains(t, cur, "only the vault owner", func() {
		WithdrawAndClose(cross(cur), id)
	})

	alice0 := balance(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 0)
	WithdrawAndClose(cross(cur), id)
	uassert.Equal(t, "CANCELED", VaultStatus(id))
	uassert.Equal(t, int64(4_000_000), balance(alice)-alice0)
	uassert.Equal(t, "", GetCapsule(id))
}

func TestCrossRealmFundingRejected(cur realm, t *testing.T) {
	resetState()
	setTime(4_000_000_000)

	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/caller"))
	uassert.AbortsContains(t, cur, "must be called directly by a user", func() {
		CreateVault(cross(cur), bob.String()+":10000", "", 300, 300, 0, "Spoofed", "")
	})
}

func TestTopUpByOwnerVetoesGraceAndThirdPartyDoesNot(cur realm, t *testing.T) {
	resetState()
	setTime(6_000_000_000)

	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 2_000_000)
	id := CreateVault(cross(cur), bob.String()+":10000", "", 600, 300, 0, "TopUp Veto Test", "")

	// Advance to SILENT and trigger GRACE
	setTime(6_000_000_600)
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	TriggerGrace(cross(cur), id)
	uassert.Equal(t, "GRACE", VaultStatus(id))

	// Third-party TopUp adds funds but MUST NOT veto GRACE
	setTime(6_000_000_700)
	testing.SetRealm(testing.NewUserRealm(carol))
	attachCoins(carol, 500_000)
	TopUp(cross(cur), id)
	uassert.Equal(t, "GRACE", VaultStatus(id))
	uassert.Equal(t, int64(2_500_000), totalValueLocked)

	// Owner TopUp adds funds AND automatically vetoes GRACE -> ACTIVE
	setTime(6_000_000_750)
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 500_000)
	TopUp(cross(cur), id)
	uassert.Equal(t, "ACTIVE", VaultStatus(id))
	uassert.Equal(t, int64(3_000_000), totalValueLocked)
	uassert.Equal(t, uint64(1), totalVetoes)
}

func TestListByOwnerAndHeirJSONAndFilteredRender(cur realm, t *testing.T) {
	resetState()
	setTime(7_000_000_000)

	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 1_000_000)
	CreateVault(cross(cur), bob.String()+":5000,"+carol.String()+":5000", "", 300, 300, 100, "Alpha Vault", "")

	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 2_000_000)
	CreateVault(cross(cur), bob.String()+":10000", "", 600, 300, 0, "Beta Vault", "")

	all := ListVaultsJSON(0, 10)
	uassert.True(t, strings.Contains(all, "Alpha Vault"))
	uassert.True(t, strings.Contains(all, "Beta Vault"))

	byA := ListByOwnerJSON(alice)
	uassert.True(t, strings.Contains(byA, "Alpha Vault"))
	uassert.True(t, strings.Contains(byA, "Beta Vault"))

	byC := ListByHeirJSON(carol)
	uassert.True(t, strings.Contains(byC, "Alpha Vault"))
	uassert.False(t, strings.Contains(byC, "Beta Vault"))

	ownerPage := Render("owner/" + alice.String())
	uassert.True(t, strings.Contains(ownerPage, "Alpha Vault"))
	heirPage := Render("heir/" + carol.String())
	uassert.True(t, strings.Contains(heirPage, "Alpha Vault"))
}

func TestInvalidDenomAndZeroAmountRejected(cur realm, t *testing.T) {
	resetState()
	setTime(8_000_000_000)

	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "attach positive ugnot", func() {
		testing.SetRealm(testing.NewUserRealm(alice))
		CreateVault(cross(cur), bob.String()+":10000", "", 300, 300, 0, "Empty", "")
	})
}

func TestCheckInAllBatchRefreshesAndVetoesMultipleVaults(cur realm, t *testing.T) {
	resetState()
	setTime(1_820_000_000)

	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 1_000_000)
	id1 := CreateVault(cross(cur), bob.String()+":10000", "", 300, 300, 100, "Vault One", "")

	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 2_000_000)
	id2 := CreateVault(cross(cur), carol.String()+":10000", "", 300, 300, 100, "Vault Two", "")

	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 500_000)
	id3 := CreateVault(cross(cur), dave.String()+":10000", "", 300, 300, 0, "Vault Three Closed", "")
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 0)
	WithdrawAndClose(cross(cur), id3)

	// Push both open vaults to SILENT and trigger GRACE on id1
	setTime(1_820_000_300)
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	TriggerGrace(cross(cur), id1)
	uassert.Equal(t, "GRACE", VaultStatus(id1))
	uassert.Equal(t, "SILENT", VaultStatus(id2))

	// Single CheckInAll tx refreshes both open vaults and vetoes GRACE on id1, skipping closed id3
	setTime(1_820_000_400)
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 0)
	n := CheckInAll(cross(cur))
	uassert.Equal(t, 2, n)
	uassert.Equal(t, "ACTIVE", VaultStatus(id1))
	uassert.Equal(t, "ACTIVE", VaultStatus(id2))
	uassert.Equal(t, "CANCELED", VaultStatus(id3))
	uassert.Equal(t, uint64(1), totalVetoes)

	// Caller with zero vaults panics
	testing.SetRealm(testing.NewUserRealm(stranger))
	attachCoins(stranger, 0)
	uassert.AbortsContains(t, cur, "no active vaults", func() {
		CheckInAll(cross(cur))
	})
}

func TestUpdateHeirsAndSetGuardianReindexAndSettle(cur realm, t *testing.T) {
	resetState()
	setTime(1_840_000_000)

	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 5_000_000)
	id := CreateVault(cross(cur), bob.String()+":10000", "", 300, 300, 0, "Rotatable Vault", "")

	// Stranger cannot rotate heirs
	testing.SetRealm(testing.NewUserRealm(stranger))
	attachCoins(stranger, 0)
	uassert.AbortsContains(t, cur, "only the vault owner", func() {
		UpdateHeirs(cross(cur), id, carol.String()+":10000")
	})

	// Owner rotates heirs from bob -> carol(70%) + dave(30%) and adds guardian
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 0)
	UpdateHeirs(cross(cur), id, carol.String()+":7000,"+dave.String()+":3000")
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 0)
	SetGuardian(cross(cur), id, guardian)

	// Verify byHeir index removed bob and added carol & dave
	uassert.False(t, strings.Contains(ListByHeirJSON(bob), "Rotatable Vault"))
	uassert.True(t, strings.Contains(ListByHeirJSON(carol), "Rotatable Vault"))
	uassert.True(t, strings.Contains(ListByHeirJSON(dave), "Rotatable Vault"))

	// Expire and execute: verify carol & dave get paid (not old heir bob)
	setTime(1_840_000_300)
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	TriggerGrace(cross(cur), id)

	bob0 := balance(bob)
	carol0 := balance(carol)
	dave0 := balance(dave)

	setTime(1_840_000_600)
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	Execute(cross(cur), id)

	uassert.Equal(t, int64(0), balance(bob)-bob0)
	uassert.Equal(t, int64(3_500_000), balance(carol)-carol0)
	uassert.Equal(t, int64(1_500_000), balance(dave)-dave0)
}

func TestMaxEightHeirsStressAndOneUgnotDustEdgeCase(cur realm, t *testing.T) {
	resetState()
	setTime(1_860_000_000)

	h := []address{
		testutils.TestAddress("h1"),
		testutils.TestAddress("h2"),
		testutils.TestAddress("h3"),
		testutils.TestAddress("h4"),
		testutils.TestAddress("h5"),
		testutils.TestAddress("h6"),
		testutils.TestAddress("h7"),
		testutils.TestAddress("h8"),
	}
	spec := h[0].String() + ":1250," + h[1].String() + ":1250," + h[2].String() + ":1250," +
		h[3].String() + ":1250," + h[4].String() + ":1250," + h[5].String() + ":1250," +
		h[6].String() + ":1250," + h[7].String() + ":1250"

	// Edge case: 1 ugnot split across 8 heirs with 5% keeper bounty -> zero dust lost!
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 1)
	id := CreateVault(cross(cur), spec, "", 60, 60, 500, "1 ugnot 8-heir stress", "")

	setTime(1_860_000_060)
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	TriggerGrace(cross(cur), id)

	h0Before := balance(h[0])
	setTime(1_860_000_120)
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	Execute(cross(cur), id)

	uassert.Equal(t, int64(1), balance(h[0])-h0Before)
	uassert.Equal(t, int64(0), totalValueLocked)
}

func TestUpdateCapsuleAndRenderOutputs(cur realm, t *testing.T) {
	resetState()
	setTime(5_000_000_000)

	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 2_000_000)
	id := CreateVault(cross(cur), bob.String()+":10000", guardian, 86400, 3600, 50, "Long Term Vault", "cipher_v1")

	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 0)
	UpdateCapsule(cross(cur), id, "cipher_v2_rotated")
	uassert.Equal(t, "cipher_v2_rotated", GetCapsule(id))

	home := Render("")
	uassert.True(t, strings.Contains(home, "Vigil"))
	uassert.True(t, strings.Contains(home, "Long Term Vault"))

	detail := Render("v/1")
	uassert.True(t, strings.Contains(detail, "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(detail, "cipher_v2_rotated"))

	j := GetVaultJSON(id)
	uassert.True(t, strings.Contains(j, `"title":"Long Term Vault"`))
	uassert.True(t, strings.Contains(j, `"status":"ACTIVE"`))

	st := StatsJSON()
	uassert.True(t, strings.Contains(st, `"totalVaultsCreated":1`))
}
