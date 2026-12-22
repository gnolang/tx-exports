package mintmark

import (
	"chain"
	"chain/banker"
	"math"
	"testing"

	"gno.land/p/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/banknote/v2"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// fakeBanker implements banker.Banker as a no-op stub to verify banker.IsCanonical rejects spoofing.
type fakeBanker struct{}

func (fakeBanker) GetCoins(address) chain.Coins            { return nil }
func (fakeBanker) GetCoin(address, string) int64           { return 0 }
func (fakeBanker) SendCoins(address, address, chain.Coins) {}
func (fakeBanker) TotalCoin(string) int64                  { return 0 }
func (fakeBanker) IssueCoin(address, string, int64)        {}
func (fakeBanker) RemoveCoin(address, string, int64)       {}

func TestSecurityMerchantOnlyBlocksDirectEOARedeem(cur realm, t *testing.T) {
	resetForTest(20000)

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	denom := CreateSeries(cross(cur), "secm", "CoFund Anti-Arb", uint8(banknote.ModeCoFunded), 1000, 0, 0, 5000, 100, true, "")

	// Attacker co-funds 10 notes paying only 5,000 ugnot (sponsor matches 5,000).
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	CoFundMint(cross(cur), "secm", aliceAddr)

	// Attacker tries to self-redeem for 10,000 ugnot -> MUST ABORT.
	issueEnvelope(chain.NewCoins(chain.NewCoin(denom, 10)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsWithMessage(t, cur, "series is merchant-only; redeem via allowlisted kiosk", func() {
		Redeem(cross(cur), "secm")
	})
}

func TestSecurityUnallowlistedRealmBlockedFromRedeemWithBanker(cur realm, t *testing.T) {
	resetForTest(21000)

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "secu", "Merchant Gate", uint8(banknote.ModeCoFunded), 1000, 0, 0, 5000, 100, true, "")

	// Canonical readonly banker from a rogue realm (not allowlisted).
	rogueRealm := testing.NewCodeRealm("gno.land/r/attacker/rogue_kiosk")
	testing.SetRealm(rogueRealm)
	ro := banker.NewReadonlyBanker()
	uassert.AbortsWithMessage(t, cur, "caller realm is not an allowlisted merchant", func() {
		RedeemWithBanker(cross(cur), ro, "secu", 5)
	})
}

func TestSecurityDirectEOABlockedFromRedeemWithBanker(cur realm, t *testing.T) {
	resetForTest(22000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "sece", "Realm Only", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")

	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	ro := banker.NewReadonlyBanker()
	uassert.AbortsWithMessage(t, cur, "RedeemWithBanker must be called by a realm", func() {
		RedeemWithBanker(cross(cur), ro, "sece", 5)
	})
}

func TestSecurityFakeNonCanonicalBankerRejected(cur realm, t *testing.T) {
	resetForTest(23000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "secf", "Canonical Check", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")

	rogueRealm := testing.NewCodeRealm("gno.land/r/attacker/fake_banker")
	testing.SetRealm(rogueRealm)
	uassert.AbortsWithMessage(t, cur, "non-canonical banker", func() {
		RedeemWithBanker(cross(cur), fakeBanker{}, "secf", 5)
	})
}

func TestSecurityOriginSendReadonlyBankerCannotMoveCoins(cur realm, t *testing.T) {
	resetForTest(24000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "secr", "Readonly Reject", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Mint(cross(cur), "secr", aliceAddr, 5)

	// Even an allowlisted realm cannot settle with a ReadonlyBanker: the pull
	// fails before any burn or ugnot payout occurs.
	kioskRealm := testing.NewCodeRealm("gno.land/r/test/readonly_caller")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	AddMerchant(cross(cur), "secr", kioskRealm.Address(), merchAddr)
	testing.SetRealm(kioskRealm)
	ro := banker.NewReadonlyBanker()
	uassert.AbortsWithMessage(t, cur, "BankerTypeReadonly cannot send coins", func() {
		RedeemWithBanker(cross(cur), ro, "secr", 5)
	})
}

func TestSecurityOverpaymentRefundedAndUnderpaymentRejected(cur realm, t *testing.T) {
	resetForTest(25000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "secd", "No Dust", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")

	// 1,500 ugnot for 1 note: 1,000 is locked, 500 comes straight back.
	ro := banker.NewReadonlyBanker()
	before := ro.GetCoin(aliceAddr, "ugnot")
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 1500)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Mint(cross(cur), "secd", aliceAddr, 1)
	uassert.Equal(t, before+500, ro.GetCoin(aliceAddr, "ugnot"))
	uassert.Equal(t, int64(1000), ro.GetCoin(SeriesSubAddr("secd"), "ugnot"))
	uassert.Equal(t, int64(0), ro.GetCoin(chain.PackageAddress(testPkgPath), "ugnot"))

	// 1,999 ugnot for 2 notes is refused outright.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 1999)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsWithMessage(t, cur, "not enough ugnot attached: need 2000", func() {
		Mint(cross(cur), "secd", aliceAddr, 2)
	})
}

func TestSecurityWrongDenomAndMultiCoinSendRejected(cur realm, t *testing.T) {
	resetForTest(26000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "secw", "Strict Denom", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")

	// Sending wrong denom to Mint must abort.
	issueEnvelope(chain.NewCoins(chain.NewCoin("fakecoin", 1000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsWithMessage(t, cur, "only ugnot may be attached to this call", func() {
		Mint(cross(cur), "secw", aliceAddr, 1)
	})

	// Sending ugnot instead of series banknote to Redeem must abort.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsWithMessage(t, cur, "must send exact series banknote denom: /"+testPkgPath+":secw", func() {
		Redeem(cross(cur), "secw")
	})

	// Sending multiple coins to Mint must abort.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 1000), chain.NewCoin("fakecoin", 1)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsWithMessage(t, cur, "only ugnot may be attached to this call", func() {
		Mint(cross(cur), "secw", aliceAddr, 1)
	})
}

func TestSecurityDonationAttackPreservesSolvencyAndReclaim(cur realm, t *testing.T) {
	resetForTest(27000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "secdon", "Donation Safe", uint8(banknote.ModeDemurrage), 1000, 1000, 6000, 0, 100, false, commonsAddr)

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 10000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Mint(cross(cur), "secdon", aliceAddr, 10)

	// Attacker directly donates 777 ugnot to sub-realm vault outside Mint().
	subAddr := SeriesSubAddr("secdon")
	testing.IssueCoins(subAddr, chain.NewCoins(chain.NewCoin("ugnot", 777)))

	// Render still reports solvent (overcollateralized) and does not break.
	detail := Render("s/secdon")
	uassert.True(t, len(detail) > 0)

	// The donation is surplus over what holders are owed, so the next sweep
	// sends it to the commons; the vault goes back to exactly 10,000.
	ro := banker.NewReadonlyBanker()
	beforeCommons := ro.GetCoin(commonsAddr, "ugnot")
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	uassert.Equal(t, int64(777), SweepCommons(cross(cur), "secdon"))
	uassert.Equal(t, beforeCommons+777, ro.GetCoin(commonsAddr, "ugnot"))
	uassert.Equal(t, int64(10000), ro.GetCoin(subAddr, "ugnot"))

	// After expiry the issuer still cannot take the holders' floor.
	testing.SetHeight(28000)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	uassert.AbortsWithMessage(t, cur, "demurrage series never close; holders can always redeem the floor", func() {
		ReclaimExpired(cross(cur), "secdon")
	})
}

func TestSecurityNonIssuerCannotAddMerchantOrReclaim(cur realm, t *testing.T) {
	resetForTest(29000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "secauth", "Issuer Auth", uint8(banknote.ModeExpiring), 1000, 100, 0, 0, 100, false, "")

	attacker := testutils.TestAddress("attacker")
	testing.SetRealm(testing.NewUserRealm(attacker))
	uassert.AbortsWithMessage(t, cur, "only series issuer can add merchants", func() {
		AddMerchant(cross(cur), "secauth", merchAddr, merchAddr)
	})

	testing.SetHeight(29100)
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(attacker))
	uassert.AbortsWithMessage(t, cur, "only series issuer can reclaim expired backing", func() {
		ReclaimExpired(cross(cur), "secauth")
	})
}

func TestSecurityMintAndCoFundModeMismatchRejected(cur realm, t *testing.T) {
	resetForTest(30000)

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "secmixc", "CoFund Only", uint8(banknote.ModeCoFunded), 1000, 0, 0, 5000, 100, true, "")

	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "secmixe", "Exp Only", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsWithMessage(t, cur, "use CoFundMint for cofunded series", func() {
		Mint(cross(cur), "secmixc", aliceAddr, 1)
	})

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	uassert.AbortsWithMessage(t, cur, "CoFundMint is only valid for cofunded series", func() {
		CoFundMint(cross(cur), "secmixe", aliceAddr)
	})
}

func TestSecurityNonCustodialBurnOnlyCannotDrainOtherHolder(cur realm, t *testing.T) {
	resetForTest(31000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	denom := CreateSeries(cross(cur), "secnc", "Non Custodial", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")

	// Mint 5 notes to Bob and 5 notes to Alice.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	Mint(cross(cur), "secnc", bobAddr, 5)

	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Mint(cross(cur), "secnc", aliceAddr, 5)

	ro := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(5), ro.GetCoin(bobAddr, denom))

	// Alice redeems 5 notes via her envelope; Bob's balance must remain 5.
	issueEnvelope(chain.NewCoins(chain.NewCoin(denom, 5)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Redeem(cross(cur), "secnc")
	uassert.Equal(t, int64(5), ro.GetCoin(bobAddr, denom))
}

func TestSecuritySupplyCapOverflowWithMaxInt64(cur realm, t *testing.T) {
	resetForTest(32000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "secov1", "Overflow Guard 1", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	Mint(cross(cur), "secov1", aliceAddr, 5)

	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "secov2", "Overflow Guard 2", uint8(banknote.ModeCoFunded), 1000, 0, 0, 5000, 100, true, "")

	// With liveSupply == 5, naive liveSupply + math.MaxInt64 wraps negative and would bypass MaxSupply.
	callerRealm := testing.NewCodeRealm("gno.land/r/attacker/overflow_mint")
	testing.SetRealm(callerRealm)
	ro := banker.NewReadonlyBanker()
	uassert.AbortsWithMessage(t, cur, "max supply exceeded", func() {
		MintWithBanker(cross(cur), ro, "secov1", math.MaxInt64, aliceAddr)
	})
	uassert.AbortsWithMessage(t, cur, "max supply exceeded", func() {
		CoFundMintWithBanker(cross(cur), ro, "secov2", math.MaxInt64, aliceAddr)
	})
}

func TestSecurityNonPayableFunctionsRejectAttachedCoins(cur realm, t *testing.T) {
	resetForTest(33000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	CreateSeries(cross(cur), "secnp", "No Payable", uint8(banknote.ModeExpiring), 1000, 100, 0, 0, 100, false, "")

	// Attaching ugnot to AddMerchant must abort so coins cannot be stranded.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	uassert.AbortsWithMessage(t, cur, "this function does not accept attached coins", func() {
		AddMerchant(cross(cur), "secnp", merchAddr, merchAddr)
	})

	// Attaching ugnot to RemoveMerchant must abort.
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	uassert.AbortsWithMessage(t, cur, "this function does not accept attached coins", func() {
		RemoveMerchant(cross(cur), "secnp", merchAddr)
	})

	// Attaching ugnot to ReclaimExpired must abort even after expiry.
	testing.SetHeight(33100)
	issueEnvelope(chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	uassert.AbortsWithMessage(t, cur, "this function does not accept attached coins", func() {
		ReclaimExpired(cross(cur), "secnp")
	})
}
