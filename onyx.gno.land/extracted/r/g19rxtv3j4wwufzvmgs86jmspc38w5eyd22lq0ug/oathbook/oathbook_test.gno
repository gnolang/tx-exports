package oathbook

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/g19rxtv3j4wwufzvmgs86jmspc38w5eyd22lq0ug/streak"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const testPkgPath = "gno.land/r/g19rxtv3j4wwufzvmgs86jmspc38w5eyd22lq0ug/oathbook"

func resetState() {
	oaths = avl.Tree{}
	users = avl.Tree{}
	nextOathID = 0
	totalOaths = 0
	activeOaths = 0
	completedOaths = 0
	expiredOaths = 0
	totalEscrowedUgnot = 0
	totalVolumeUgnot = 0
	totalClaimedUgnot = 0
	totalSlashedUgnot = 0
	totalKeeperRewardsUgnot = 0
	totalCheckIns = 0
	totalCheers = 0
}

// attachUgnot simulates an EOA attaching ugnot to a MsgCall: in real chain
// execution the bank keeper credits the realm address before the call runs.
// Note: testing.SetRealm must be called directly in the Test*(cur realm, ...)
// frame so that `cur` is updated for the upcoming cross(cur) call.
func attachUgnot(ugnot int64) {
	realmAddr := chain.PackageAddress(testPkgPath)
	coins := chain.NewCoins(chain.NewCoin(Denom, ugnot))
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)
}

func vaultBalance() int64 {
	realmAddr := chain.PackageAddress(testPkgPath)
	return banker.NewReadonlyBanker().GetCoin(realmAddr, Denom)
}

func addrBalance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

// skipSeconds advances the test block clock (each height advances 5 seconds in gno test).
func skipSeconds(secs int64) {
	heights := (secs + 4) / 5
	if heights < 1 {
		heights = 1
	}
	testing.SkipHeights(heights)
}

func TestFullLifecycle_SponsorCheerClaimAndVaultConservation(cur realm, t *testing.T) {
	defer resetState()

	alice := testutils.TestAddress("alice_creator")
	bob := testutils.TestAddress("bob_beneficiary")
	carol := testutils.TestAddress("carol_sponsor")
	dave := testutils.TestAddress("dave_cheerleader")

	initialVault := vaultBalance()
	initialAlice := addrBalance(alice)

	// 1. Alice creates a 2-day (2 check-in, 1-hour window) Oath staking 1 GNOT.
	testing.SetRealm(testing.NewUserRealm(alice))
	attachUgnot(1_000_000)
	id := CreateOath(cross(cur), "Ship Oathbook MVP", "Build & test Gno escrow realm", 2, 1, bob)
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, initialVault+1_000_000, vaultBalance())
	uassert.Equal(t, int64(1_000_000), totalEscrowedUgnot)

	// 2. Carol sponsors 0.5 GNOT into Alice's active Oath.
	testing.SetRealm(testing.NewUserRealm(carol))
	attachUgnot(500_000)
	Sponsor(cross(cur), id, "You got this, ship it!")
	uassert.Equal(t, initialVault+1_500_000, vaultBalance())
	uassert.Equal(t, int64(1_500_000), totalEscrowedUgnot)

	// 3. Dave cheers on Alice.
	testing.SetRealm(testing.NewUserRealm(dave))
	testing.SetOriginSend(nil)
	Cheer(cross(cur), id, "LFG! Rooted in Gno!")

	// 4. Unauthorized user cannot check in.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "unauthorized: only oath creator can check in", func() {
		CheckIn(cross(cur), id, "https://github.com/batqwq/oathbook", "impostor")
	})

	// 5. Alice performs check-in #1 immediately.
	testing.SetRealm(testing.NewUserRealm(alice))
	CheckIn(cross(cur), id, "https://github.com/batqwq/oathbook/commit/aaa", "Day 1: streak package done")

	// Immediate second check-in must fail due to 15-min cooldown on 1-hour window.
	uassert.AbortsWithMessage(t, cur, streak.ErrCooldownActive.Error(), func() {
		CheckIn(cross(cur), id, "https://github.com/batqwq/oathbook/commit/bbb", "too fast")
	})

	// Claim before completion must fail.
	uassert.AbortsWithMessage(t, cur, "oath is not completed yet", func() {
		Claim(cross(cur), id)
	})

	// 6. Advance 20 minutes (past 15-min cooldown, inside 1-hour window) and finish check-in #2.
	skipSeconds(1200)
	testing.SetRealm(testing.NewUserRealm(alice))
	CheckIn(cross(cur), id, "https://github.com/batqwq/oathbook/commit/bbb", "Day 2: realm tests green")

	o := getOath(id)
	uassert.Equal(t, string(streak.StatusCompleted), string(o.Tracker.Status))
	uassert.Equal(t, uint64(0), activeOaths)
	uassert.Equal(t, uint64(1), completedOaths)

	// Sponsoring a completed oath must fail.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 50_000)))
	uassert.AbortsWithMessage(t, cur, "can only sponsor an active oath", func() {
		Sponsor(cross(cur), id, "late sponsor")
	})

	// Unauthorized user cannot claim.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "unauthorized: only oath creator can claim", func() {
		Claim(cross(cur), id)
	})

	// 7. Alice claims 100% of stake (1 GNOT) + sponsor pool (0.5 GNOT) = 1.5 GNOT.
	testing.SetRealm(testing.NewUserRealm(alice))
	Claim(cross(cur), id)

	// Vault conservation invariant: vault returns to exact initialVault, Alice received exact 1.5 GNOT.
	uassert.Equal(t, initialVault, vaultBalance())
	uassert.Equal(t, int64(0), totalEscrowedUgnot)
	uassert.Equal(t, initialAlice+1_500_000, addrBalance(alice))
	uassert.Equal(t, int64(1_500_000), totalClaimedUgnot)

	// Verified finisher badge incremented.
	aliceProfile := getUser(alice.String())
	uassert.Equal(t, 1, aliceProfile.CompletedCount)
	uassert.Equal(t, 2, aliceProfile.BestStreak)

	// 8. Double-claim and post-claim expire must both fail!
	uassert.AbortsWithMessage(t, cur, "oath already claimed or settled", func() {
		Claim(cross(cur), id)
	})
	skipSeconds(7200)
	testing.SetRealm(testing.NewUserRealm(dave))
	uassert.AbortsWithMessage(t, cur, "oath is already settled", func() {
		Expire(cross(cur), id)
	})
}

func TestExpire_90_10_SlashAndZeroDustRounding(cur realm, t *testing.T) {
	defer resetState()

	alice := testutils.TestAddress("alice_slashed")
	charity := testutils.TestAddress("charity_beneficiary")
	sponsor := testutils.TestAddress("sponsor_pool")
	keeper := testutils.TestAddress("keeper_bot")

	initialVault := vaultBalance()
	initialCharity := addrBalance(charity)
	initialKeeper := addrBalance(keeper)

	// Use odd amounts to verify zero-dust rounding conservation:
	// stake = 100_003 ugnot, sponsor = 10_004 ugnot => totalPool = 110_007 ugnot
	// keeper (10%) = 110_007 * 1000 / 10000 = 11_000 ugnot
	// beneficiary (90% + remainder) = 110_007 - 11_000 = 99_007 ugnot
	// sum = 110_007 ugnot (ZERO dust!)
	testing.SetRealm(testing.NewUserRealm(alice))
	attachUgnot(100_003)
	id := CreateOath(cross(cur), "Daily 5km Run", "No excuses", 5, 1, charity)

	testing.SetRealm(testing.NewUserRealm(sponsor))
	attachUgnot(10_004)
	Sponsor(cross(cur), id, "Run forest run")

	uassert.Equal(t, initialVault+110_007, vaultBalance())

	// Keeper cannot expire before window lapses (1h = 3600s).
	skipSeconds(1800)
	testing.SetRealm(testing.NewUserRealm(keeper))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, streak.ErrNotExpiredYet.Error(), func() {
		Expire(cross(cur), id)
	})

	// Advance past 1-hour deadline.
	skipSeconds(1805)

	// Creator can no longer check in once window lapsed.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, streak.ErrWindowExpired.Error(), func() {
		CheckIn(cross(cur), id, "https://strava.com/late", "too late")
	})

	// Permissionless keeper triggers Expire.
	testing.SetRealm(testing.NewUserRealm(keeper))
	Expire(cross(cur), id)

	// Verify exact 90/10 payout and zero-dust vault conservation.
	uassert.Equal(t, initialVault, vaultBalance())
	uassert.Equal(t, int64(0), totalEscrowedUgnot)
	uassert.Equal(t, initialCharity+99_007, addrBalance(charity))
	uassert.Equal(t, initialKeeper+11_000, addrBalance(keeper))
	uassert.Equal(t, uint64(0), activeOaths)
	uassert.Equal(t, uint64(1), expiredOaths)

	// Double-expire fails.
	uassert.AbortsWithMessage(t, cur, "oath is already settled", func() {
		Expire(cross(cur), id)
	})
}

func TestExpire_WhenBeneficiaryIsKeeper(cur realm, t *testing.T) {
	defer resetState()

	alice := testutils.TestAddress("alice_selfkeep")
	ben := testutils.TestAddress("ben_is_keeper")

	initialVault := vaultBalance()
	initialBen := addrBalance(ben)

	testing.SetRealm(testing.NewUserRealm(alice))
	attachUgnot(250_000)
	id := CreateOath(cross(cur), "Read 30 pages", "Every day", 3, 1, ben)

	skipSeconds(3610)
	testing.SetRealm(testing.NewUserRealm(ben))
	testing.SetOriginSend(nil)
	Expire(cross(cur), id)

	// Beneficiary acting as keeper receives 100% (90% + 10%) in one clean transfer.
	uassert.Equal(t, initialVault, vaultBalance())
	uassert.Equal(t, initialBen+250_000, addrBalance(ben))
}

func TestInputValidationAndSecurityGuards(cur realm, t *testing.T) {
	defer resetState()

	alice := testutils.TestAddress("alice_val")
	bob := testutils.TestAddress("bob_val")

	// Below minimum stake rejected.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, MinStakeUgnot-1)))
	uassert.AbortsWithMessage(t, cur, "stake below minimum: need at least 100000ugnot", func() {
		CreateOath(cross(cur), "Tiny stake", "nope", 3, 24, bob)
	})

	// Wrong denomination rejected.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("uatom", 1_000_000)))
	uassert.AbortsWithMessage(t, cur, "only ugnot denomination is accepted", func() {
		CreateOath(cross(cur), "Wrong coin", "nope", 3, 24, bob)
	})

	// Self-beneficiary rejected.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, MinStakeUgnot)))
	uassert.AbortsWithMessage(t, cur, "beneficiary cannot be the creator", func() {
		CreateOath(cross(cur), "Self deal", "nope", 3, 24, alice)
	})

	// Empty title rejected.
	uassert.AbortsWithMessage(t, cur, "title cannot be empty", func() {
		CreateOath(cross(cur), "   ", "desc", 3, 24, bob)
	})

	// Invalid targetCount / windowHours rejected.
	uassert.AbortsWithMessage(t, cur, "targetCount must be between 1 and 365", func() {
		CreateOath(cross(cur), "Zero target", "desc", 0, 24, bob)
	})
	uassert.AbortsWithMessage(t, cur, "windowHours must be between 1 and 720", func() {
		CreateOath(cross(cur), "Zero window", "desc", 3, 0, bob)
	})

	// Non-EOA code realm call to CreateOath rejected.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/attacker"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, MinStakeUgnot)))
	uassert.AbortsWithMessage(t, cur, "only direct user calls (maketx call) accepted", func() {
		CreateOath(cross(cur), "Code call", "nope", 3, 24, bob)
	})
}

func TestMixedOathsVaultConservationAndFilters(cur realm, t *testing.T) {
	defer resetState()

	alice := testutils.TestAddress("alice_mix")
	bob := testutils.TestAddress("bob_mix")
	carol := testutils.TestAddress("carol_mix")
	keeper := testutils.TestAddress("keeper_mix")

	initialVault := vaultBalance()

	// Oath #1 (Alice): 1-check-in oath, completed & waiting to be claimed ("claimable").
	testing.SetRealm(testing.NewUserRealm(alice))
	attachUgnot(300_000)
	id1 := CreateOath(cross(cur), "Oath One", "Complete me", 1, 2, bob)
	testing.SetOriginSend(nil)
	CheckIn(cross(cur), id1, "", "Done in one shot")

	// Oath #2 (Carol): 1-hour window, will become expirable without being settled yet.
	testing.SetRealm(testing.NewUserRealm(carol))
	attachUgnot(400_000)
	id2 := CreateOath(cross(cur), "Oath Two", "Will expire", 2, 1, bob)

	// Oath #3 (Alice): 24-hour window, remains active.
	testing.SetRealm(testing.NewUserRealm(alice))
	attachUgnot(500_000)
	_ = CreateOath(cross(cur), "Oath Three", "Long horizon", 5, 24, bob)

	// Vault holds 300k + 400k + 500k = 1.2M ugnot.
	uassert.Equal(t, initialVault+1_200_000, vaultBalance())
	uassert.Equal(t, int64(1_200_000), totalEscrowedUgnot)

	// Advance 61 minutes: Oath #2 is now expirable, Oath #3 still active, Oath #1 still claimable.
	skipSeconds(3660)

	claimableJSON := ListOathsJSON(0, 10, "claimable")
	uassert.True(t, strings.Contains(claimableJSON, `"total":1`))
	uassert.True(t, strings.Contains(claimableJSON, `"id":1`))

	expirableJSON := ListOathsJSON(0, 10, "expirable")
	uassert.True(t, strings.Contains(expirableJSON, `"total":1`))
	uassert.True(t, strings.Contains(expirableJSON, `"id":2`))

	activeJSON := ListOathsJSON(0, 10, "active")
	uassert.True(t, strings.Contains(activeJSON, `"total":1`))
	uassert.True(t, strings.Contains(activeJSON, `"id":3`))

	// Pagination check on "all": offset=1, limit=1 returns only middle item (id 2).
	pageJSON := ListOathsJSON(1, 1, "all")
	uassert.True(t, strings.Contains(pageJSON, `"total":3`))
	uassert.True(t, strings.Contains(pageJSON, `"id":2`))
	uassert.False(t, strings.Contains(pageJSON, `"id":3`))

	// Settle Oath #1 (claim) and Oath #2 (expire); only Oath #3's 500k stays locked.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	Claim(cross(cur), id1)

	testing.SetRealm(testing.NewUserRealm(keeper))
	Expire(cross(cur), id2)

	uassert.Equal(t, initialVault+500_000, vaultBalance())
	uassert.Equal(t, int64(500_000), totalEscrowedUgnot)
}

func TestJSONQueriesAndRenderRoutes(cur realm, t *testing.T) {
	defer resetState()

	alice := testutils.TestAddress("alice_render")
	bob := testutils.TestAddress("bob_render")
	carol := testutils.TestAddress("carol_render")

	// Empty home & 404 routes work cleanly.
	uassert.True(t, strings.Contains(Render(""), "Oathbook"))
	uassert.True(t, strings.Contains(Render("/"), "No Oaths sworn yet"))
	uassert.True(t, strings.Contains(Render("oath/999"), "404"))
	uassert.True(t, strings.Contains(Render("unknown"), "404"))
	uassert.True(t, strings.Contains(GetOathJSON(999), `"error":"oath not found"`))

	// Create 2 Oaths (one completed & claimed, one active).
	testing.SetRealm(testing.NewUserRealm(alice))
	attachUgnot(1_000_000)
	id1 := CreateOath(cross(cur), `Write "Clean" Gno`, "Line1\nLine2", 1, 24, bob)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	CheckIn(cross(cur), id1, "https://github.com/batqwq/oathbook", "Shipped!")
	Claim(cross(cur), id1)

	testing.SetRealm(testing.NewUserRealm(carol))
	attachUgnot(2_000_000)
	id2 := CreateOath(cross(cur), "30-Day Rust & Gno Sprint", "Build every day", 30, 24, bob)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	Cheer(cross(cur), id2, "Keep the streak alive!")

	// Verify JSON query helpers.
	oath1JSON := GetOathJSON(id1)
	uassert.True(t, strings.Contains(oath1JSON, `"id":1`))
	uassert.True(t, strings.Contains(oath1JSON, `\"Clean\"`)) // RFC 8259 quote escaping
	uassert.True(t, strings.Contains(oath1JSON, `Line1\nLine2`))
	uassert.True(t, strings.Contains(oath1JSON, `"claimed":true`))
	uassert.True(t, strings.Contains(oath1JSON, `"proof_url":"https://github.com/batqwq/oathbook"`))

	listAll := ListOathsJSON(0, 10, "all")
	uassert.True(t, strings.Contains(listAll, `"total":2`))
	// Newest-first ordering: id 2 appears before id 1.
	uassert.True(t, strings.Index(listAll, `"id":2`) < strings.Index(listAll, `"id":1`))

	listActive := ListOathsJSON(0, 10, "active")
	uassert.True(t, strings.Contains(listActive, `"total":1`))
	uassert.True(t, strings.Contains(listActive, `"id":2`))

	statsJSON := GetStatsJSON()
	uassert.True(t, strings.Contains(statsJSON, `"total_oaths":2`))
	uassert.True(t, strings.Contains(statsJSON, `"completed_oaths":1`))
	uassert.True(t, strings.Contains(statsJSON, `"active_oaths":1`))
	uassert.True(t, strings.Contains(statsJSON, `"total_escrowed_ugnot":2000000`))
	uassert.True(t, strings.Contains(statsJSON, `"total_claimed_ugnot":1000000`))
	uassert.True(t, strings.Contains(statsJSON, `"total_cheers":1`))

	userJSON := GetUserJSON(alice.String())
	uassert.True(t, strings.Contains(userJSON, `"completed_count":1`))
	uassert.True(t, strings.Contains(userJSON, `"oath_ids":[1]`))

	// Verify all Render() routes.
	homeMD := Render("/")
	uassert.True(t, strings.Contains(homeMD, "30-Day Rust & Gno Sprint"))
	uassert.True(t, strings.Contains(homeMD, "2 GNOT"))

	detailMD := Render("/oath/2")
	uassert.True(t, strings.Contains(detailMD, "Oath #2"))
	uassert.True(t, strings.Contains(detailMD, "Keep the streak alive!"))
	uassert.True(t, strings.Contains(detailMD, "🟨"))

	userMD := Render("/user/" + alice.String())
	uassert.True(t, strings.Contains(userMD, "🏅 1 Verified Finisher"))

	lbMD := Render("/leaderboard")
	uassert.True(t, strings.Contains(lbMD, "Top Verified Finishers"))
	uassert.True(t, strings.Contains(lbMD, shortAddr(alice.String())))
}
