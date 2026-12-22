package mintmark

import (
	"chain"
	"chain/banker"
	"math"
	"strings"
	"testing"

	"gno.land/p/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/banknote/v2"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const testPkgPath = "gno.land/r/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/mintmark/v2"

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

// holderSends models a holder attaching notes to a call: the notes leave the
// holder and arrive at the realm, so TotalCoin stays equal to real supply.
// (issueEnvelope alone creates the notes at the realm, which double counts.)
func holderSends(holder address, denom string, units int64) {
	testing.IssueCoins(holder, chain.Coins{chain.Coin{Denom: denom, Amount: -units}})
	issueEnvelope(chain.NewCoins(chain.NewCoin(denom, units)))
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
	units := Mint(cross(cur), "expone", aliceAddr, 10)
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

	// Mint 20 notes at the start of the window (20,000 ugnot).
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 20000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Mint(cross(cur), "demone", aliceAddr, 20)

	ro := banker.NewReadonlyBanker()
	subAddr := SeriesSubAddr("demone")
	uassert.Equal(t, int64(20000), ro.GetCoin(subAddr, "ugnot"))

	// Halfway to expiry (height 2500) a note is worth 80%. Alice redeems 10.
	testing.SetHeight(2500)
	beforeAlice := ro.GetCoin(aliceAddr, "ugnot")
	beforeCommons := ro.GetCoin(commonsAddr, "ugnot")

	holderSends(aliceAddr, denom, 10)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	payout := Redeem(cross(cur), "demone")
	uassert.Equal(t, int64(8000), payout)
	uassert.Equal(t, beforeAlice+8000, ro.GetCoin(aliceAddr, "ugnot"))
	// The commons receives the decay of all 20 notes so far (20 x 200), not
	// only of the 10 redeemed: decay accrues on every note while it is held.
	uassert.Equal(t, beforeCommons+4000, ro.GetCoin(commonsAddr, "ugnot"))
	// The vault holds exactly what the 10 remaining notes are worth.
	uassert.Equal(t, int64(8000), ro.GetCoin(subAddr, "ugnot"))

	// At expiry the series does not close: reclaim is refused...
	testing.SetHeight(3000)
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	uassert.AbortsWithMessage(t, cur, "demurrage series never close; holders can always redeem the floor", func() {
		ReclaimExpired(cross(cur), "demone")
	})

	// ...and long after expiry Alice still gets the 60% floor.
	testing.SetHeight(9000)
	holderSends(aliceAddr, denom, 10)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.Equal(t, int64(6000), Redeem(cross(cur), "demone"))
	uassert.Equal(t, beforeCommons+6000, ro.GetCoin(commonsAddr, "ugnot"))
	uassert.Equal(t, int64(0), ro.GetCoin(subAddr, "ugnot"))
	uassert.Equal(t, int64(0), ro.TotalCoin(denom))
}

func TestDemurrageLateMinterPaysCurrentValueAndGetsChange(cur realm, t *testing.T) {
	resetForTest(3000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "demtwo", "Late Mint", uint8(banknote.ModeDemurrage), 1000, 1000, 6000, 0, 500, false, commonsAddr)

	// Halfway through the window a note costs 800, not 1000.
	testing.SetHeight(3500)
	uassert.Equal(t, int64(8000), MintCost("demtwo", 10))

	ro := banker.NewReadonlyBanker()
	beforeBob := ro.GetCoin(bobAddr, "ugnot")
	// Bob attaches 10,000 ugnot for 10 notes and gets 2,000 back.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 10000)))
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	Mint(cross(cur), "demtwo", bobAddr, 10)
	uassert.Equal(t, beforeBob+2000, ro.GetCoin(bobAddr, "ugnot"))
	uassert.Equal(t, int64(8000), ro.GetCoin(SeriesSubAddr("demtwo"), "ugnot"))

	// Redeeming right away returns what he paid: no hidden loss for minting late.
	q, _, _, _ := Quote("demtwo", 10)
	uassert.Equal(t, int64(8000), q)

	// Paying less than today's price is refused.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 799)))
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	uassert.AbortsWithMessage(t, cur, "not enough ugnot attached: need 800", func() {
		Mint(cross(cur), "demtwo", bobAddr, 1)
	})

	// 250 blocks later (rate 70%) anyone can sweep the accrued decay.
	testing.SetHeight(3750)
	beforeCommons := ro.GetCoin(commonsAddr, "ugnot")
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.Equal(t, int64(1000), SweepCommons(cross(cur), "demtwo"))
	uassert.Equal(t, beforeCommons+1000, ro.GetCoin(commonsAddr, "ugnot"))
	uassert.Equal(t, int64(7000), ro.GetCoin(SeriesSubAddr("demtwo"), "ugnot"))
	// A second sweep in the same block finds nothing.
	uassert.Equal(t, int64(0), SweepCommons(cross(cur), "demtwo"))
}

func TestDemurrageRequiresExplicitCommons(cur realm, t *testing.T) {
	resetForTest(3000)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	uassert.AbortsWithMessage(t, cur, "demurrage series need an explicit commons address", func() {
		CreateSeries(cross(cur), "nocomm", "No Commons", uint8(banknote.ModeDemurrage), 1000, 1000, 6000, 0, 500, false, "")
	})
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

func TestIssuerWithdrawsOnlyUnusedMatchPool(cur realm, t *testing.T) {
	resetForTest(5100)

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "cofwd", "Perpetual Match", uint8(banknote.ModeCoFunded), 1000, 0, 0, 5000, 100, true, "")

	// Alice co-funds 4 notes: she pays 2,000, the pool matches 2,000 -> pool 3,000 left.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 2000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.Equal(t, int64(4), CoFundMint(cross(cur), "cofwd", aliceAddr))

	ro := banker.NewReadonlyBanker()
	subAddr := SeriesSubAddr("cofwd")
	uassert.Equal(t, int64(7000), ro.GetCoin(subAddr, "ugnot"))

	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	uassert.AbortsWithMessage(t, cur, "only series issuer can withdraw the match pool", func() {
		WithdrawMatchPool(cross(cur), "cofwd", 1000)
	})

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	uassert.AbortsWithMessage(t, cur, "amount must be between 1 and the unused match pool", func() {
		WithdrawMatchPool(cross(cur), "cofwd", 3001)
	})

	issuerBefore := ro.GetCoin(issuerAddr, "ugnot")
	uassert.Equal(t, int64(0), WithdrawMatchPool(cross(cur), "cofwd", 3000))
	uassert.Equal(t, issuerBefore+3000, ro.GetCoin(issuerAddr, "ugnot"))
	// The 4,000 ugnot backing Alice's 4 notes stays in the vault.
	uassert.Equal(t, int64(4000), ro.GetCoin(subAddr, "ugnot"))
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
	Mint(cross(cur), "isoa", aliceAddr, 7)

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 9000)))
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	Mint(cross(cur), "isob", bobAddr, 9)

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
	u1 := Mint(cross(cur), "rcpt", "", 3)
	uassert.Equal(t, int64(3), u1)

	// Explicit recipient sends notes to bob.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	u2 := Mint(cross(cur), "rcpt", bobAddr, 2)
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
	Mint(cross(cur), "capone", aliceAddr, 5)

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	uassert.AbortsWithMessage(t, cur, "max supply exceeded", func() {
		Mint(cross(cur), "capone", bobAddr, 1)
	})
}

func TestMerchantAllowlistAddRemove(cur realm, t *testing.T) {
	resetForTest(8000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "mchk", "Allowlist Test", uint8(banknote.ModeCoFunded), 1000, 0, 0, 5000, 50, true, "")

	kioskAddr := testutils.TestAddress("kiosk_realm")
	uassert.False(t, IsMerchant("mchk", kioskAddr))

	AddMerchant(cross(cur), "mchk", kioskAddr, merchAddr)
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
	uassert.True(t, strings.Contains(detail, "Demurrage Curve"))
	uassert.True(t, strings.Contains(detail, "gnokey maketx call"))

	sim := Render("sim/rndr/50/2500")
	uassert.True(t, strings.Contains(sim, "Zero-Gas Simulator"))
	uassert.True(t, strings.Contains(sim, "Holder + Commons == Face Value"))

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
	CreateSeries(cross(cur), "simf", "Sim Fallback", uint8(banknote.ModeDemurrage), 1000, 500, 6000, 0, 100, false, commonsAddr)
	simBad := Render("sim/simf/notanumber/-99")
	uassert.True(t, strings.Contains(simBad, "Zero-Gas Simulator"))
}

func TestReclaimExpiredRejectsBeforeExpiryAndDoubleReclaim(cur realm, t *testing.T) {
	resetForTest(12000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "recl", "Reclaim Guard", uint8(banknote.ModeExpiring), 1000, 200, 0, 0, 100, false, "")

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 2000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Mint(cross(cur), "recl", aliceAddr, 2)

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

func TestKioskURLKeepsVersionSuffix(t *testing.T) {
	saved := baseURL
	defer func() { baseURL = saved }()
	baseURL = "/r/g1abc/mintmark/v2"
	uassert.Equal(t, "/r/g1abc/mintmark_kiosk/v2", kioskBaseURL())
	baseURL = "/r/g1abc/mintmark"
	uassert.Equal(t, "/r/g1abc/mintmark_kiosk", kioskBaseURL())
	baseURL = "/r/g1abc/mintmark/vx"
	uassert.Equal(t, "/r/g1abc/mintmark/vx_kiosk", kioskBaseURL())
}

func TestRPCRemoteMatchesChain(t *testing.T) {
	uassert.Equal(t, "https://rpc.gno.land:443", rpcRemoteFor("gnoland-1"))
	uassert.Equal(t, "https://rpc.onyx.testnets.gno.land:443", rpcRemoteFor("onyx-1"))
}
