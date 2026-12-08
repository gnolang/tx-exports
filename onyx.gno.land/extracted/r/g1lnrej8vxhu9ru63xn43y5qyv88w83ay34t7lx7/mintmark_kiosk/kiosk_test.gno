package mintmark_kiosk

import (
	"chain"
	"chain/banker"
	"math"
	"strings"
	"testing"

	"gno.land/p/g1lnrej8vxhu9ru63xn43y5qyv88w83ay34t7lx7/banknote"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1lnrej8vxhu9ru63xn43y5qyv88w83ay34t7lx7/mintmark"
)

const (
	kioskPkgPath = "gno.land/r/g1lnrej8vxhu9ru63xn43y5qyv88w83ay34t7lx7/mintmark_kiosk"
)

var (
	issuerAddr   = testutils.TestAddress("kiosk_issuer")
	patronAddr   = testutils.TestAddress("kiosk_patron")
	merchantAddr = testutils.TestAddress("kiosk_merchant")
	commonsAddr  = testutils.TestAddress("kiosk_commons")
)

func setupKioskTest(height int64) {
	owner = issuerAddr
	initKioskState()
	testing.SetHeight(height)
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
}

func fundKiosk(coins chain.Coins) {
	testing.IssueCoins(chain.PackageAddress(kioskPkgPath), coins)
	testing.SetOriginSend(coins)
	testing.SetOriginSpend(nil)
}

func TestKioskCoFundedOneTxCheckoutE2E(cur realm, t *testing.T) {
	setupKioskTest(40000)

	// 1. Issuer creates 50:50 CoFunded "kbrew" series and allowlists this kiosk realm.
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	denom := mintmark.CreateSeries(cross(cur), "kbrew", "Tavern Brew Note", uint8(banknote.ModeCoFunded), 1000, 0, 0, 5000, 100, true, "")
	mintmark.AddMerchant(cross(cur), "kbrew", KioskAddress())
	AddItem(cross(cur), "mead", "Honey Mead", "Spiced tavern honey mead", "kbrew", 10, merchantAddr)
	uassert.Equal(t, 1, ItemCount())

	// 2. Fund match pool (10,000 ugnot) and co-fund mint 10 kbrew for patron (5,000 ugnot user share)
	// via canonical RealmSend banker from the test realm.
	testing.SetRealm(testing.NewCodeRealm(kioskPkgPath))
	testing.IssueCoins(KioskAddress(), chain.NewCoins(chain.NewCoin("ugnot", 15000)))
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	mintmark.TopUpMatchPoolWithBanker(cross(cur), rb, "kbrew", 10000)
	minted := mintmark.CoFundMintWithBanker(cross(cur), rb, "kbrew", 10, patronAddr)
	uassert.Equal(t, int64(10), minted)

	// 3. Patron pays 10 kbrew to Kiosk in 1-Tx (zero approve()) -> merchant receives 10,000 ugnot instantly.
	ro := banker.NewReadonlyBanker()
	beforeMerchant := ro.GetCoin(merchantAddr, "ugnot")

	fundKiosk(chain.NewCoins(chain.NewCoin(denom, 10)))
	testing.SetRealm(testing.NewUserRealm(patronAddr))
	settled := Buy(cross(cur), "mead")

	uassert.Equal(t, int64(10000), settled)
	uassert.Equal(t, beforeMerchant+10000, ro.GetCoin(merchantAddr, "ugnot"))
	uassert.Equal(t, 1, ReceiptCount())
	uassert.Equal(t, int64(5000), ro.GetCoin(mintmark.SeriesSubAddr("kbrew"), "ugnot"))
}

func TestKioskDemurrageCheckoutSplitsCommons(cur realm, t *testing.T) {
	setupKioskTest(41000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	denom := mintmark.CreateSeries(cross(cur), "kfrei", "Tavern Freigeld", uint8(banknote.ModeDemurrage), 1000, 1000, 6000, 0, 100, false, commonsAddr)
	AddItem(cross(cur), "coffee", "Commons Coffee", "Roasted house blend", "kfrei", 10, merchantAddr)

	testing.SetRealm(testing.NewCodeRealm(kioskPkgPath))
	testing.IssueCoins(KioskAddress(), chain.NewCoins(chain.NewCoin("ugnot", 10000)))
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	mintmark.MintWithBanker(cross(cur), rb, "kfrei", 10, patronAddr)

	// Advance to midpoint (41500): rate = 8000 bps -> 8,000 merchant + 2,000 commons.
	testing.SetHeight(41500)
	ro := banker.NewReadonlyBanker()
	beforeMerch := ro.GetCoin(merchantAddr, "ugnot")
	beforeCommons := ro.GetCoin(commonsAddr, "ugnot")

	fundKiosk(chain.NewCoins(chain.NewCoin(denom, 10)))
	testing.SetRealm(testing.NewUserRealm(patronAddr))
	settled := Buy(cross(cur), "coffee")

	uassert.Equal(t, int64(8000), settled)
	uassert.Equal(t, beforeMerch+8000, ro.GetCoin(merchantAddr, "ugnot"))
	uassert.Equal(t, beforeCommons+2000, ro.GetCoin(commonsAddr, "ugnot"))
	uassert.Equal(t, int64(0), ro.GetCoin(mintmark.SeriesSubAddr("kfrei"), "ugnot"))
}

func TestKioskRejectsUnallowlistedMerchantOnlySeries(cur realm, t *testing.T) {
	setupKioskTest(42000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	denom := mintmark.CreateSeries(cross(cur), "knoal", "No Allowlist", uint8(banknote.ModeCoFunded), 1000, 0, 0, 5000, 100, true, "")
	AddItem(cross(cur), "blocked", "Blocked Item", "Not allowlisted", "knoal", 10, merchantAddr)

	testing.SetRealm(testing.NewCodeRealm(kioskPkgPath))
	testing.IssueCoins(KioskAddress(), chain.NewCoins(chain.NewCoin("ugnot", 10000)))
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	mintmark.TopUpMatchPoolWithBanker(cross(cur), rb, "knoal", 5000)
	mintmark.CoFundMintWithBanker(cross(cur), rb, "knoal", 10, patronAddr)

	fundKiosk(chain.NewCoins(chain.NewCoin(denom, 10)))
	testing.SetRealm(testing.NewUserRealm(patronAddr))
	uassert.AbortsWithMessage(t, cur, "caller realm is not an allowlisted merchant", func() {
		Buy(cross(cur), "blocked")
	})
}

func TestKioskRejectsUnderpaymentAndOverpayment(cur realm, t *testing.T) {
	setupKioskTest(43000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	denom := mintmark.CreateSeries(cross(cur), "kamt", "Exact Price", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")
	AddItem(cross(cur), "pass", "Forge Pass", "Workshop pass", "kamt", 10, merchantAddr)

	// Underpayment (9 instead of 10).
	fundKiosk(chain.NewCoins(chain.NewCoin(denom, 9)))
	testing.SetRealm(testing.NewUserRealm(patronAddr))
	uassert.AbortsWithMessage(t, cur, "payment amount must equal exact item price", func() {
		Buy(cross(cur), "pass")
	})

	// Overpayment (11 instead of 10).
	fundKiosk(chain.NewCoins(chain.NewCoin(denom, 11)))
	testing.SetRealm(testing.NewUserRealm(patronAddr))
	uassert.AbortsWithMessage(t, cur, "payment amount must equal exact item price", func() {
		Buy(cross(cur), "pass")
	})
}

func TestKioskRejectsWrongDenomAndUnknownItem(cur realm, t *testing.T) {
	setupKioskTest(44000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	denom := mintmark.CreateSeries(cross(cur), "kden", "Denom Check", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")
	AddItem(cross(cur), "mug", "Tavern Mug", "Stoneware mug", "kden", 5, merchantAddr)

	fundKiosk(chain.NewCoins(chain.NewCoin("ugnot", 5)))
	testing.SetRealm(testing.NewUserRealm(patronAddr))
	uassert.AbortsWithMessage(t, cur, "must pay with exact series denom: "+denom, func() {
		Buy(cross(cur), "mug")
	})

	fundKiosk(chain.NewCoins(chain.NewCoin("ugnot", 5)))
	testing.SetRealm(testing.NewUserRealm(patronAddr))
	uassert.AbortsWithMessage(t, cur, "item not found: ghost", func() {
		Buy(cross(cur), "ghost")
	})
}

func TestKioskRejectsExpiredNotes(cur realm, t *testing.T) {
	setupKioskTest(45000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	denom := mintmark.CreateSeries(cross(cur), "kexp", "Expiring Voucher", uint8(banknote.ModeExpiring), 1000, 50, 0, 0, 100, false, "")
	AddItem(cross(cur), "ticket", "Meal Ticket", "Valid 50 blocks", "kexp", 5, merchantAddr)

	testing.SetRealm(testing.NewCodeRealm(kioskPkgPath))
	testing.IssueCoins(KioskAddress(), chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	mintmark.MintWithBanker(cross(cur), rb, "kexp", 5, patronAddr)

	testing.SetHeight(45050) // expired
	fundKiosk(chain.NewCoins(chain.NewCoin(denom, 5)))
	testing.SetRealm(testing.NewUserRealm(patronAddr))
	uassert.AbortsWithMessage(t, cur, "series has expired", func() {
		Buy(cross(cur), "ticket")
	})
}

func TestKioskAddItemAuthAndValidation(cur realm, t *testing.T) {
	setupKioskTest(46000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	mintmark.CreateSeries(cross(cur), "kval", "Validation", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")

	// Non-owner rejected.
	testing.SetRealm(testing.NewUserRealm(patronAddr))
	uassert.AbortsWithMessage(t, cur, "only kiosk owner can add items", func() {
		AddItem(cross(cur), "bad", "Bad", "desc", "kval", 5, merchantAddr)
	})

	// Unknown series rejected.
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	uassert.AbortsWithMessage(t, cur, "unknown mintmark series: missing", func() {
		AddItem(cross(cur), "bad2", "Bad", "desc", "missing", 5, merchantAddr)
	})

	// Zero price rejected.
	uassert.AbortsWithMessage(t, cur, "price units must be positive", func() {
		AddItem(cross(cur), "bad3", "Bad", "desc", "kval", 0, merchantAddr)
	})
}

func TestKioskRenderAndAPIState(cur realm, t *testing.T) {
	setupKioskTest(47000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	mintmark.CreateSeries(cross(cur), "krnd", "Render Note", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")
	AddItem(cross(cur), "ale", "Tavern Ale", "Freshly poured pint", "krnd", 5, merchantAddr)

	home := Render("")
	uassert.True(t, strings.Contains(home, "# MintMark Tavern Kiosk"))
	uassert.True(t, strings.Contains(home, "Tavern Ale"))
	uassert.True(t, strings.Contains(home, "Pay 5 krnd (1-Tx)"))
	uassert.True(t, strings.Contains(home, "gnokey maketx call"))

	api := Render("api/state")
	uassert.True(t, strings.HasPrefix(api, `{"kioskAddr":`))
	uassert.True(t, strings.Contains(api, `"id":"ale"`))
}

func TestKioskAddItemRejectsAttachedCoinsAndOverflowPrice(cur realm, t *testing.T) {
	setupKioskTest(48000)

	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	mintmark.CreateSeries(cross(cur), "kovf", "Overflow Price", uint8(banknote.ModeExpiring), 1000, 500, 0, 0, 100, false, "")

	// Attached coins rejected so callers never strand ugnot in the kiosk realm.
	fundKiosk(chain.NewCoins(chain.NewCoin("ugnot", 1000)))
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	uassert.AbortsWithMessage(t, cur, "this function does not accept attached coins", func() {
		AddItem(cross(cur), "stray", "Stray Coins", "desc", "kovf", 5, merchantAddr)
	})

	// Overflowing priceUnits rejected upfront so Render() can never panic.
	testing.SetOriginSend(nil)
	testing.SetOriginSpend(nil)
	testing.SetRealm(testing.NewUserRealm(issuerAddr))
	uassert.AbortsWithMessage(t, cur, "units * backing per unit overflows int64", func() {
		AddItem(cross(cur), "huge", "Overflow Item", "desc", "kovf", math.MaxInt64/2, merchantAddr)
	})
}
