package mintmark

import (
	"chain"
	"chain/banker"
	"math"
	"strings"
	"testing"

	"gno.land/p/g1lnrej8vxhu9ru63xn43y5qyv88w83ay34t7lx7/banknote"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const testPkgPath = "gno.land/r/g1lnrej8vxhu9ru63xn43y5qyv88w83ay34t7lx7/mintmark"

var (
	issuerAddr  = testutils.TestAddress("issuer")
	aliceAddr   = testutils.TestAddress("alice")
	bobAddr     = testutils.TestAddress("bob")
	commonsAddr = testutils.TestAddress("commons")
	merchAddr   = testutils.TestAddress("merchant_payout")
)

func resetForTest(height int64) {
	initState()
	testing.SetHeight(height)
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
}

// issueEnvelope funds the realm address with coins and sets the simulated
// tx OriginSend envelope. Callers MUST invoke testing.SetRealm(...) directly
// in their own test frame immediately after (SetRealm binds to the caller frame).
func issueEnvelope(coins chain.Coins) {
	realmAddr := chain.PackageAddress(testPkgPath)
	testing.IssueCoins(realmAddr, coins)
	testing.SetOriginSend(coins)
	testing.SetOriginSpend(nil)
}

func TestExpiringSeriesLifecycle(cur realm, t *testing.T) {
	resetForTest(1000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	denom := CreateSeries(cross(cur), "expone", "Builder Grant", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")
	uassert.Equal(t, "/"+testPkgPath+":expone", denom)
	uassert.True(t, HasSeries("expone"))

	// Alice mints 10 notes (10,000 ugnot).
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 10000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	units := Mint(cross(cur), "expone", aliceAddr)
	uassert.Equal(t, int64(10), units)

	ro := banker.NewReadonlyBanker()
	subAddr := SeriesSubAddr("expone")
	uassert.Equal(t, int64(10000), ro.GetCoin(subAddr, "ugnot"))
	uassert.Equal(t, int64(10), ro.TotalCoin(denom))
	uassert.Equal(t, int64(10), ro.GetCoin(aliceAddr, denom))

	// Alice redeems 4 notes before expiry (height 1499).
	testing.SetHeight(1499)
	beforeAlice := ro.GetCoin(aliceAddr, "ugnot")
	issueEnvelope(chain.NewCoins(chain.NewCoin(denom, 4)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	payout := Redeem(cross(cur), "expone")
	uassert.Equal(t, int64(4000), payout)
	uassert.Equal(t, beforeAlice+4000, ro.GetCoin(aliceAddr, "ugnot"))
	uassert.Equal(t, int64(6000), ro.GetCoin(subAddr, "ugnot"))

	// Advance to exact ExpiryHeight (1500): Redeem must abort.
	testing.SetHeight(1500)
	issueEnvelope(chain.NewCoins(chain.NewCoin(denom, 2)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsWithMessage(t, cur, "series has expired", func() {
		Redeem(cross(cur), "expone")
	})

	// Issuer reclaims all remaining 6,000 ugnot from isolated sub-realm vault.
	beforeIssuer := ro.GetCoin(issuerAddr, "ugnot")
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	reclaimed := ReclaimExpired(cross(cur), "expone")
	uassert.Equal(t, int64(6000), reclaimed)
	uassert.Equal(t, beforeIssuer+6000, ro.GetCoin(issuerAddr, "ugnot"))
	uassert.Equal(t, int64(0), ro.GetCoin(subAddr, "ugnot"))
}

func TestDemurrageSeriesLifecycleAndCommonsFlow(cur realm, t *testing.T) {
	resetForTest(2000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	denom := CreateSeries(cross(cur), "demone", "Tavern Freigeld", uint8(banknote.ModeDemurrage), 1000, 1000, 6000, 0, 500, false, commonsAddr)

	// Mint 20 notes (20,000 ugnot).
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 20000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Mint(cross(cur), "demone", aliceAddr)

	ro := banker.NewReadonlyBanker()
	subAddr := SeriesSubAddr("demone")
	uassert.Equal(t, int64(20000), ro.GetCoin(subAddr, "ugnot"))

	// Move halfway to expiry (height 2500 -> rate 8000 bps: 80% holder, 20% commons).
	testing.SetHeight(2500)
	beforeAlice := ro.GetCoin(aliceAddr, "ugnot")
	beforeCommons := ro.GetCoin(commonsAddr, "ugnot")

	issueEnvelope(chain.NewCoins(chain.NewCoin(denom, 10)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	payout := Redeem(cross(cur), "demone")
	uassert.Equal(t, int64(8000), payout)
	uassert.Equal(t, beforeAlice+8000, ro.GetCoin(aliceAddr, "ugnot"))
	uassert.Equal(t, beforeCommons+2000, ro.GetCoin(commonsAddr, "ugnot"))
	uassert.Equal(t, int64(10000), ro.GetCoin(subAddr, "ugnot"))

	// Move to expiry (3000) and reclaim cleanly.
	testing.SetHeight(3000)
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	ReclaimExpired(cross(cur), "demone")
	uassert.Equal(t, int64(0), ro.GetCoin(subAddr, "ugnot"))
}

func TestDemurrageUnredeemedReclaimProtectsCommonsShare(cur realm, t *testing.T) {
	resetForTest(3000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "demtwo", "Commons Protected", uint8(banknote.ModeDemurrage), 1000, 1000, 6000, 0, 500, false, commonsAddr)

	// Mint 10 notes (10,000 ugnot), nobody redeems before expiry.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 10000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Mint(cross(cur), "demtwo", aliceAddr)

	ro := banker.NewReadonlyBanker()
	beforeCommons := ro.GetCoin(commonsAddr, "ugnot")
	beforeIssuer := ro.GetCoin(issuerAddr, "ugnot")

	testing.SetHeight(4000)
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	issuerOut := ReclaimExpired(cross(cur), "demtwo")

	// 60% floor -> 6,000 to issuer, 40% decay -> 4,000 to commonsAddr.
	uassert.Equal(t, int64(6000), issuerOut)
	uassert.Equal(t, beforeIssuer+6000, ro.GetCoin(issuerAddr, "ugnot"))
	uassert.Equal(t, beforeCommons+4000, ro.GetCoin(commonsAddr, "ugnot"))
	uassert.Equal(t, int64(0), ro.GetCoin(SeriesSubAddr("demtwo"), "ugnot"))
}

func TestCoFundedSeriesLifecycleAndPoolExhaustion(cur realm, t *testing.T) {
	resetForTest(5000)

	// Create 50:50 CoFunded series with 5,000 ugnot initial sponsor pool.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	denom := CreateSeries(cross(cur), "cofone", "Tavern Match", uint8(banknote.ModeCoFunded), 1000, 0, 0, 5000, 100, true, "")

	ro := banker.NewReadonlyBanker()
	subAddr := SeriesSubAddr("cofone")
	uassert.Equal(t, int64(5000), ro.GetCoin(subAddr, "ugnot"))

	// Top up another 2,500 ugnot -> pool = 7,500 ugnot.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 2500)))
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	newPool := TopUpMatchPool(cross(cur), "cofone")
	uassert.Equal(t, int64(7500), newPool)
	uassert.Equal(t, int64(7500), ro.GetCoin(subAddr, "ugnot"))

	// Alice pays 5,000 ugnot -> matched with 5,000 ugnot -> mints 10 notes (10,000 backing).
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	minted := CoFundMint(cross(cur), "cofone", aliceAddr)
	uassert.Equal(t, int64(10), minted)
	uassert.Equal(t, int64(10), ro.TotalCoin(denom))
	uassert.Equal(t, int64(12500), ro.GetCoin(subAddr, "ugnot"))

	// Pool only has 2,500 left; trying to co-fund 10 more notes (needs 5,000 match) must abort.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsWithMessage(t, cur, "insufficient sponsor match pool", func() {
		CoFundMint(cross(cur), "cofone", aliceAddr)
	})
}

func TestSubRealmVaultIsolationAcrossSeries(cur realm, t *testing.T) {
	resetForTest(6000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "isoa", "Series A", uint8(banknote.ModeExpiring), 1000, 100, 0, 0, 50, false, "")
	CreateSeries(cross(cur), "isob", "Series B", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 50, false, "")

	subA := SeriesSubAddr("isoa")
	subB := SeriesSubAddr("isob")
	uassert.NotEqual(t, subA.String(), subB.String())

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 7000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Mint(cross(cur), "isoa", aliceAddr)

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 9000)))
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	Mint(cross(cur), "isob", bobAddr)

	ro := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(7000), ro.GetCoin(subA, "ugnot"))
	uassert.Equal(t, int64(9000), ro.GetCoin(subB, "ugnot"))

	// Expire and reclaim Series A at height 6100; Series B vault must remain 100% untouched.
	testing.SetHeight(6100)
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	ReclaimExpired(cross(cur), "isoa")

	uassert.Equal(t, int64(0), ro.GetCoin(subA, "ugnot"))
	uassert.Equal(t, int64(9000), ro.GetCoin(subB, "ugnot"))
}

func TestMintDefaultRecipientAndCustomRecipient(cur realm, t *testing.T) {
	resetForTest(7000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	denom := CreateSeries(cross(cur), "rcpt", "Gift Note", uint8(banknote.ModeExpiring), 500, 500, 0, 0, 50, false, "")

	// Blank recipient defaults to caller (alice).
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 1500)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	u1 := Mint(cross(cur), "rcpt", "")
	uassert.Equal(t, int64(3), u1)

	// Explicit recipient sends notes to bob.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	u2 := Mint(cross(cur), "rcpt", bobAddr)
	uassert.Equal(t, int64(2), u2)

	ro := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(3), ro.GetCoin(aliceAddr, denom))
	uassert.Equal(t, int64(2), ro.GetCoin(bobAddr, denom))
}

func TestMaxSupplyCapEnforcement(cur realm, t *testing.T) {
	resetForTest(7500)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "capone", "Capped", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 5, false, "")

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Mint(cross(cur), "capone", aliceAddr)

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	uassert.AbortsWithMessage(t, cur, "max supply exceeded", func() {
		Mint(cross(cur), "capone", bobAddr)
	})
}

func TestMerchantAllowlistAddRemove(cur realm, t *testing.T) {
	resetForTest(8000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "mchk", "Allowlist Test", uint8(banknote.ModeCoFunded), 1000, 0, 0, 5000, 50, true, "")

	kioskAddr := testutils.TestAddress("kiosk_realm")
	uassert.False(t, IsMerchant("mchk", kioskAddr))

	AddMerchant(cross(cur), "mchk", kioskAddr)
	uassert.True(t, IsMerchant("mchk", kioskAddr))

	RemoveMerchant(cross(cur), "mchk", kioskAddr)
	uassert.False(t, IsMerchant("mchk", kioskAddr))
}

func TestReadonlyQuoteAndGetters(cur realm, t *testing.T) {
	resetForTest(9000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "qchk", "Quote Check", uint8(banknote.ModeDemurrage), 1000, 1000, 5000, 0, 100, false, commonsAddr)

	uassert.Equal(t, 1, SeriesCount())
	uassert.True(t, HasSeries("qchk"))
	uassert.False(t, HasSeries("nope"))
	uassert.Equal(t, "/"+testPkgPath+":qchk", SeriesDenom("qchk"))

	testing.SetHeight(9500) // midpoint: 7500 bps
	holder, commons, rate, expired := Quote("qchk", 10)
	uassert.Equal(t, int64(7500), holder)
	uassert.Equal(t, int64(2500), commons)
	uassert.Equal(t, int64(7500), rate)
	uassert.False(t, expired)
}

func TestRenderHomeDetailSimAndAPIState(cur realm, t *testing.T) {
	resetForTest(10000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "rndr", "Render Freigeld", uint8(banknote.ModeDemurrage), 1000, 5000, 6000, 0, 1000, false, commonsAddr)

	home := Render("")
	uassert.True(t, strings.Contains(home, "# MintMark"))
	uassert.True(t, strings.Contains(home, "<gno-columns>"))
	uassert.True(t, strings.Contains(home, "<gno-columns-sep>"))
	uassert.True(t, strings.Contains(home, "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(home, `<gno-form exec="CreateSeries">`))
	uassert.False(t, strings.Contains(home, "(:s/"), "must use absolute gnoweb paths, never relative (:route)")

	detail := Render("s/rndr")
	uassert.True(t, strings.Contains(detail, "Consensus Proof of Reserves"))
	uassert.True(t, strings.Contains(detail, "Gesell Demurrage Curve"))
	uassert.True(t, strings.Contains(detail, "gnokey maketx call"))

	sim := Render("sim/rndr/50/2500")
	uassert.True(t, strings.Contains(sim, "Zero-Gas Simulator"))
	uassert.True(t, strings.Contains(sim, "Zero-Dust Check"))

	api := Render("api/state")
	uassert.True(t, strings.HasPrefix(api, `{"chainId":`))
	uassert.True(t, strings.Contains(api, `"symbol":"rndr"`))
	uassert.True(t, strings.Contains(api, `"solvent":true`))
}

func TestRenderSanitizesXSSAndMarkdownInjection(cur realm, t *testing.T) {
	resetForTest(11000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	maliciousTitle := `Bad <script>alert(1)</script> [click](javascript:alert(1))`
	CreateSeries(cross(cur), "xsst", maliciousTitle, uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")

	home := Render("")
	uassert.False(t, strings.Contains(home, "<script>alert(1)</script>"))
	detail := Render("s/xsst")
	uassert.False(t, strings.Contains(detail, "<script>alert(1)</script>"))
}

func TestRenderUnknownSeriesAndInvalidSimParams(cur realm, t *testing.T) {
	resetForTest(11500)

	notFound := Render("s/doesnotexist")
	uassert.True(t, strings.Contains(notFound, "Series Not Found"))

	simMissing := Render("sim/doesnotexist/10/100")
	uassert.True(t, strings.Contains(simMissing, "Series Not Found"))

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "simf", "Sim Fallback", uint8(banknote.ModeDemurrage), 1000, 500, 6000, 0, 100, false, "")
	simBad := Render("sim/simf/notanumber/-99")
	uassert.True(t, strings.Contains(simBad, "Zero-Gas Simulator"))
}

func TestReclaimExpiredRejectsBeforeExpiryAndDoubleReclaim(cur realm, t *testing.T) {
	resetForTest(12000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "recl", "Reclaim Guard", uint8(banknote.ModeExpiring), 1000, 200, 0, 0, 100, false, "")

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 2000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Mint(cross(cur), "recl", aliceAddr)

	// Before expiry (12199): must abort.
	testing.SetHeight(12199)
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	uassert.AbortsWithMessage(t, cur, "series has not expired yet", func() {
		ReclaimExpired(cross(cur), "recl")
	})

	// At expiry (12200): succeeds once.
	testing.SetHeight(12200)
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	ReclaimExpired(cross(cur), "recl")

	// Second call must abort.
	uassert.AbortsWithMessage(t, cur, "series has already been reclaimed", func() {
		ReclaimExpired(cross(cur), "recl")
	})
}

func TestRenderBoundaryHighBackingLowMaxSupplyAndHugeDelta(cur realm, t *testing.T) {
	resetForTest(13000)

	// BackingPerUnit near MaxInt64/10 with MaxSupply = 2:
	// 100 * BackingPerUnit and 10 * BackingPerUnit would both overflow int64 if unclamped!
	highBacking := int64(math.MaxInt64 / 10)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "hiback", "High Denom Note", uint8(banknote.ModeExpiring), highBacking, 500, 0, 0, 2, false, "")

	home := Render("")
	uassert.True(t, strings.Contains(home, "Mint 2 hiback"))
	uassert.True(t, strings.Contains(home, "Mode values"))

	detail := Render("s/hiback")
	uassert.True(t, strings.Contains(detail, "**100.0%**"), "clamped sample quote must render 100.0%, not 0.0%")
	uassert.True(t, strings.Contains(detail, "Mint 1 hiback"))
	uassert.True(t, strings.Contains(detail, "Mint 2 hiback"))
	uassert.False(t, strings.Contains(detail, `<gno-form exec="Mint">`), "Mint gno-form must not be emitted")
	uassert.False(t, strings.Contains(detail, `<gno-form exec="CoFundMint">`), "CoFundMint gno-form must not be emitted")
	uassert.True(t, strings.Contains(detail, `<gno-form exec="AddMerchant">`))

	// Simulator with delta = MaxInt64 must clamp instead of overflowing negative.
	sim := Render("sim/hiback/999/9223372036854775807")
	uassert.True(t, strings.Contains(sim, "Zero-Gas Simulator"))
	uassert.False(t, strings.Contains(sim, "Simulated Block | `#-"), "targetHeight must never overflow negative")
}

func TestRenderExpiredAndReclaimedSeriesUI(cur realm, t *testing.T) {
	resetForTest(14000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "exui", "Expiring UI", uint8(banknote.ModeExpiring), 1000, 100, 0, 0, 50, false, "")

	// Active: shows Mint preset buttons, hides ReclaimExpired.
	activeDetail := Render("s/exui")
	uassert.True(t, strings.Contains(activeDetail, "Mint 10 exui"))
	uassert.False(t, strings.Contains(activeDetail, "Reclaim Expired Vault"))

	// Expired (unreclaimed): hides Mint buttons, renders ReclaimExpired button, form, and CLI.
	testing.SetHeight(14100)
	expiredHome := Render("")
	uassert.False(t, strings.Contains(expiredHome, "Mint 10 exui"))
	uassert.True(t, strings.Contains(expiredHome, "Reclaim Expired Vault"))

	expiredDetail := Render("s/exui")
	uassert.False(t, strings.Contains(expiredDetail, "Mint 10 exui"))
	uassert.True(t, strings.Contains(expiredDetail, "Reclaim Expired Vault"))
	uassert.True(t, strings.Contains(expiredDetail, `<gno-form exec="ReclaimExpired">`))
	uassert.True(t, strings.Contains(expiredDetail, "-func ReclaimExpired"))

	// After ReclaimExpired: hides both Mint and ReclaimExpired, shows RECLAIMED status.
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	ReclaimExpired(cross(cur), "exui")

	reclaimedDetail := Render("s/exui")
	uassert.False(t, strings.Contains(reclaimedDetail, "Mint 10 exui"))
	uassert.False(t, strings.Contains(reclaimedDetail, `<gno-form exec="ReclaimExpired">`))
	uassert.True(t, strings.Contains(reclaimedDetail, "RECLAIMED (EXPIRED SETTLED)"))
}
