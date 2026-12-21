package shop_test

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/r/akkadia/beta/v2/shop"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/akkadia/beta/abt"
	"gno.land/r/akkadia/beta/admin"
	"gno.land/r/akkadia/beta/msm"
	"gno.land/r/akkadia/beta/v1/equipment"
)

const shopPath = "gno.land/r/akkadia/beta/v2/shop"

var testAdmin = testutils.TestAddress("shopAdmin")
var buyer = testutils.TestAddress("shopBuyer")

func setupShop(cur realm) {
	testing.SetOriginSend(chain.Coins{})
	if admin.GetAdmin() != testAdmin {
		testing.SetOriginCaller(admin.GetAdmin())
		testing.SetRealm(testing.NewUserRealm(admin.GetAdmin()))
		admin.TransferAdmin(cross(cur), testAdmin)
		testing.SetOriginCaller(testAdmin)
		testing.SetRealm(testing.NewUserRealm(testAdmin))
		admin.AcceptAdmin(cross(cur))
	}
	testing.SetOriginCaller(testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	shop.SetPaused(cross(cur), false)
	shop.SetPurchaseFee(cross(cur), 0)
	shop.AddToken(cross(cur), "gno.land/r/akkadia/beta/msm")
	shop.ClearPrices(cross(cur))
	equipment.SetMintRealm(cross(cur), shopPath, true)
}

func TestPrices(cur realm, t *testing.T) {
	setupShop(cur)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	uassert.AbortsWithMessage(t, cur, "invalid product kind", func() {
		shop.SetPricesBatch(cross(cur), "msm", "item", "3:7")
	})
	shop.SetPricesBatch(cross(cur), "abt", "equipment", "20:15|3:7")
	shop.SetPricesBatch(cross(cur), "gnot", "equipment", "3:30|21:1")
	shop.SetPricesBatch(cross(cur), "abt", "equipment", "3:9|25:1")
	abtPage := shop.ListPrices("abt", "equipment", 0, 1)
	uassert.Equal(t, 3, abtPage.Total)
	uassert.Equal(t, 1, len(abtPage.Rows))
	uassert.Equal(t, "3", abtPage.Rows[0]["definitionId"])
	uassert.Equal(t, "9", abtPage.Rows[0]["unitPrice"])
	gnotPage := shop.ListPrices("gnot", "equipment", 0, 2)
	uassert.Equal(t, 2, gnotPage.Total)
	uassert.Equal(t, "3", gnotPage.Rows[0]["definitionId"])
	uassert.Equal(t, "30", gnotPage.Rows[0]["unitPrice"])
	uassert.Equal(t, "21", gnotPage.Rows[1]["definitionId"])
	uassert.Equal(t, "25", shop.ListPrices("abt", "equipment", 2, 1).Rows[0]["definitionId"])
	uassert.Equal(t, 0, len(shop.ListPrices("gnot", "equipment", 2, 1).Rows))
	uassert.AbortsWithMessage(t, cur, "invalid price list range", func() { shop.ListPrices("abt", "equipment", -1, 1) })
	uassert.AbortsWithMessage(t, cur, "invalid price list range", func() { shop.ListPrices("gnot", "equipment", 0, 101) })
	for _, tc := range []struct{ rows, msg string }{
		{"3:4|03:5", "duplicate definition id"},
		{"3:4|8:-1", "invalid price row"},
		{"3:4|8:9223372036854775808", "invalid price row"},
		{"3:4|", "invalid price row"},
		{"4294967296:1", "invalid price row"},
	} {
		uassert.AbortsWithMessage(t, cur, tc.msg, func() { shop.SetPricesBatch(cross(cur), "abt", "equipment", tc.rows) })
		uassert.Equal(t, int64(9), shop.GetPrice("abt", "equipment", 3))
	}
	var rows []string
	for i := 0; i < 100; i++ {
		rows = append(rows, strconv.Itoa(i)+":2")
	}
	batch := strings.Join(rows, "|")
	uassert.AbortsWithMessage(t, cur, "batch exceeds 100", func() { shop.SetPricesBatch(cross(cur), "abt", "equipment", batch+"|100:2") })
	shop.ClearPrices(cross(cur))
	shop.SetPricesBatch(cross(cur), "gnot", "equipment", batch)
	first := shop.ListPrices("gnot", "equipment", 0, 1)
	uassert.Equal(t, 100, first.Total)
	uassert.Equal(t, "0", first.Rows[0]["definitionId"])
	shop.SetPrice(cross(cur), "gnot", "equipment", 4294967295, 9223372036854775807)
	last := shop.ListPrices("gnot", "equipment", 100, 1)
	uassert.Equal(t, "4294967295", last.Rows[0]["definitionId"])
	uassert.Equal(t, "9223372036854775807", last.Rows[0]["unitPrice"])
	uassert.Equal(t, int64(9223372036854775807), shop.GetPrice("gnot", "equipment", 4294967295))
	uassert.Equal(t, int64(0), shop.GetPrice("abt", "equipment", 4294967295))
	shop.SetPrice(cross(cur), "gnot", "equipment", 3, 0)
	uassert.Equal(t, int64(0), shop.GetPrice("gnot", "equipment", 3))
	shop.ClearPrices(cross(cur))
	uassert.Equal(t, 0, shop.ListPrices("gnot", "equipment", 0, 100).Total)
}

func TestPurchasesAndWithdrawals(cur realm, t *testing.T) {
	setupShop(cur)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	shop.SetPrice(cross(cur), "abt", "equipment", 10, 2)
	shop.SetPrice(cross(cur), "gnot", "equipment", 10, 3)
	abt.SetFrozen(cross(cur), false)
	abt.Mint(cross(cur), buyer, 100)
	shopAddr := chain.PackageAddress(shopPath)
	collector := admin.GetFeeCollector()
	abtBefore := abt.BalanceOf(shopAddr)
	coins := banker.NewReadonlyBanker()
	gnotBefore := coins.GetCoins(collector).AmountOf("ugnot")
	collectorABT := abt.BalanceOf(collector)
	testing.SetOriginSend(chain.Coins{})
	testing.SetOriginCaller(buyer)
	testing.SetRealm(testing.NewUserRealm(buyer))
	abt.Approve(cross(cur), shopAddr, 2)
	uassert.Equal(t, int64(2), shop.TokenAllowance("abt", buyer, shopAddr))
	uassert.Equal(t, abt.BalanceOf(buyer), shop.TokenBalance("abt", buyer))
	id := shop.BuyEquipment(cross(cur), "abt", 10, 2)
	uassert.Equal(t, buyer, equipment.OwnerOf(id))
	uassert.Equal(t, int64(0), abt.Allowance(buyer, shopAddr))
	uassert.Equal(t, abtBefore+2, abt.BalanceOf(shopAddr))
	// OriginSend in a Gno test supplies context only. Fund the realm as MsgCall would.
	testing.IssueCoins(shopAddr, chain.Coins{{"ugnot", 3}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 3}})
	next := shop.BuyEquipment(cross(cur), "gnot", 10, 3)
	uassert.Equal(t, id+1, next)
	uassert.Equal(t, buyer, equipment.OwnerOf(next))
	testing.SetOriginSend(chain.Coins{})
	testing.SetOriginCaller(testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	shop.ClearPrices(cross(cur))
	shop.Withdraw(cross(cur), "gnot", 3)
	shop.Withdraw(cross(cur), "abt", 2)
	uassert.Equal(t, gnotBefore+3, coins.GetCoins(collector).AmountOf("ugnot"))
	uassert.Equal(t, collectorABT+2, abt.BalanceOf(collector))
	uassert.Equal(t, abtBefore, abt.BalanceOf(shopAddr))
}

func TestPaymentChecks(cur realm, t *testing.T) {
	setupShop(cur)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	shop.SetPrice(cross(cur), "abt", "equipment", 1, 5)
	shop.SetPrice(cross(cur), "gnot", "equipment", 1, 6)
	abt.SetFrozen(cross(cur), true)
	testing.SetOriginSend(chain.Coins{})
	testing.SetOriginCaller(buyer)
	testing.SetRealm(testing.NewUserRealm(buyer))
	before := equipment.BalanceOf(buyer)
	uassert.AbortsWithMessage(t, cur, "abt is frozen", func() { shop.BuyEquipment(cross(cur), "abt", 1, 5) })
	uassert.AbortsWithMessage(t, cur, "unit price changed", func() { shop.BuyEquipment(cross(cur), "abt", 1, 4) })
	uassert.AbortsWithMessage(t, cur, "not for sale", func() { shop.BuyEquipment(cross(cur), "abt", 2, 0) })
	uassert.AbortsWithMessage(t, cur, "not for sale", func() { shop.BuyEquipment(cross(cur), "gnot", 2, 0) })
	for _, coins := range []chain.Coins{{}, {{"ugnot", 5}}, {{"ugnot", 7}}, {{"other", 6}}, {{"other", 1}, {"ugnot", 6}}} {
		testing.SetOriginSend(coins)
		uassert.AbortsWithMessage(t, cur, "exact payment required", func() { shop.BuyEquipment(cross(cur), "gnot", 1, 6) })
	}
	uassert.AbortsWithMessage(t, cur, "attached coins not allowed", func() { shop.BuyEquipment(cross(cur), "abt", 1, 5) })
	uassert.Equal(t, before, equipment.BalanceOf(buyer))
	testing.SetOriginSend(chain.Coins{{"ugnot", 6}})
	uassert.AbortsWithMessage(t, cur, "unit price changed", func() {
		shop.BuyEquipment(cross(cur), "gnot", 1, 5)
	})
	uassert.Equal(t, before, equipment.BalanceOf(buyer))
	shop.BuyEquipment(cross(cur), "gnot", 1, 6)
	uassert.Equal(t, before+1, equipment.BalanceOf(buyer))
}

func TestDirectAuthority(cur realm, t *testing.T) {
	setupShop(cur)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginSend(chain.Coins{})
	testing.SetOriginCaller(buyer)
	testing.SetRealm(testing.NewUserRealm(buyer))
	priceChanges := []func(){
		func() { shop.SetPaused(cross(cur), true) },
		func() { shop.SetPurchaseFee(cross(cur), 1) },
		func() { shop.SetPrice(cross(cur), "abt", "equipment", 1, 1) },
		func() { shop.SetPrice(cross(cur), "gnot", "equipment", 1, 1) },
		func() { shop.SetPricesBatch(cross(cur), "abt", "equipment", "1:1") },
		func() { shop.SetPricesBatch(cross(cur), "gnot", "equipment", "1:1") },
	}
	for _, call := range priceChanges {
		uassert.AbortsWithMessage(t, cur, "admin access required", call)
	}
	uassert.AbortsWithMessage(t, cur, "admin access required", func() { shop.ClearPrices(cross(cur)) })
	uassert.AbortsWithMessage(t, cur, "admin access required", func() { shop.Withdraw(cross(cur), "abt", 1) })
	uassert.AbortsWithMessage(t, cur, "admin access required", func() { shop.Withdraw(cross(cur), "gnot", 1) })
	testing.SetOriginSend(chain.Coins{})
	testing.SetOriginCaller(testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/akkadia/beta/relay"))
	for _, call := range append(priceChanges,
		func() { shop.Withdraw(cross(cur), "gnot", 1) },
		func() { shop.BuyEquipment(cross(cur), "gnot", 1, 1) },
		func() { shop.BuyEquipment(cross(cur), "abt", 1, 1) },
	) {
		uassert.AbortsWithMessage(t, cur, "contract calls not allowed: function must be called directly by user", call)
	}
}

func TestTokenCheckout(cur realm, t *testing.T) {
	setupShop(cur)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	shop.SetPricesBatch(cross(cur), "msm", "equipment", "1190100:90000000")
	shop.SetPricesBatch(cross(cur), "abt", "equipment", "1190100:10")
	uassert.Equal(t, int64(10), shop.GetPrice("abt", "equipment", 1190100))
	uassert.Equal(t, "90000000", shop.ListPrices("msm", "equipment", 0, 10).Rows[0]["unitPrice"])
	uassert.AbortsWithMessage(t, cur, "unsupported shop token", func() {
		shop.SetPricesBatch(cross(cur), "unknown", "equipment", "1:1")
	})
	msm.Mint(cross(cur), buyer, 90_000_001)
	shopAddr := chain.PackageAddress(shopPath)
	testing.SetOriginCaller(buyer)
	testing.SetRealm(testing.NewUserRealm(buyer))
	msm.Approve(cross(cur), shopAddr, 90_000_000)
	before := msm.BalanceOf(buyer)
	uassert.AbortsWithMessage(t, cur, "unit price changed", func() {
		shop.BuyEquipment(cross(cur), "msm", 1190100, 90)
	})
	uassert.Equal(t, before, msm.BalanceOf(buyer))
	id := shop.BuyEquipment(cross(cur), "msm", 1190100, 90_000_000)
	uassert.Equal(t, buyer, equipment.OwnerOf(id))
	uassert.Equal(t, int64(1), msm.BalanceOf(buyer))
	uassert.Equal(t, int64(0), msm.Allowance(buyer, shopAddr))
	testing.SetOriginCaller(testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	collected := msm.BalanceOf(admin.GetFeeCollector())
	shop.RemoveToken(cross(cur), "gno.land/r/akkadia/beta/msm")
	shop.Withdraw(cross(cur), "msm", 90_000_000)
	shop.AddToken(cross(cur), "gno.land/r/akkadia/beta/msm")
	uassert.Equal(t, collected+90_000_000, msm.BalanceOf(admin.GetFeeCollector()))
	shop.ClearPrices(cross(cur))
	uassert.Equal(t, 0, shop.ListPrices("msm", "equipment", 0, 10).Total)
}

func TestTokenConfig(cur realm, t *testing.T) {
	setupShop(cur)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	abtPath := "gno.land/r/akkadia/beta/abt"
	msmPath := "gno.land/r/akkadia/beta/msm"
	shop.SetPricesBatch(cross(cur), "msm", "equipment", "10:90000000")
	shop.SetPrice(cross(cur), "gnot", "equipment", 10, 1)
	uassert.AbortsWithMessage(t, cur, "unregistered token realm", func() {
		shop.AddToken(cross(cur), "gno.land/r/akkadia/beta/other")
	})
	abtRow := shop.ListTokens()[0]
	uassert.Equal(t, "ABT", abtRow["symbol"])
	uassert.Equal(t, abtPath, abtRow["path"])
	uassert.Equal(t, "6", abtRow["decimals"])
	shop.RemoveToken(cross(cur), abtPath)
	shop.RemoveToken(cross(cur), msmPath)
	uassert.Equal(t, 0, len(shop.ListTokens()))
	testing.SetOriginCaller(buyer)
	testing.SetRealm(testing.NewUserRealm(buyer))
	uassert.AbortsWithMessage(t, cur, "admin access required", func() {
		shop.AddToken(cross(cur), msmPath)
	})
	uassert.AbortsWithMessage(t, cur, "admin access required", func() {
		shop.RemoveToken(cross(cur), msmPath)
	})
	uassert.AbortsWithMessage(t, cur, "unsupported shop token", func() {
		shop.BuyEquipment(cross(cur), "abt", 10, 90)
	})
	uassert.AbortsWithMessage(t, cur, "unsupported shop token", func() {
		shop.BuyEquipment(cross(cur), "msm", 10, 90_000_000)
	})
	before := equipment.BalanceOf(buyer)
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	shop.BuyEquipment(cross(cur), "gnot", 10, 1)
	uassert.Equal(t, before+1, equipment.BalanceOf(buyer))
	testing.SetOriginSend(chain.Coins{})
	testing.SetOriginCaller(testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	shop.AddToken(cross(cur), msmPath)
	rows := shop.ListTokens()
	uassert.Equal(t, 1, len(rows))
	uassert.Equal(t, 3, len(rows[0]))
	uassert.Equal(t, "MSM", rows[0]["symbol"])
	uassert.Equal(t, msmPath, rows[0]["path"])
	uassert.Equal(t, "6", rows[0]["decimals"])
	shop.AddToken(cross(cur), abtPath)
	uassert.Equal(t, "90000000", shop.ListPrices("msm", "equipment", 0, 1).Rows[0]["unitPrice"])
}

func TestCurrencyPrices(cur realm, t *testing.T) {
	setupShop(cur)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	for i, currency := range []string{"gnot", "abt", "msm"} {
		shop.SetPrice(cross(cur), currency, "equipment", 1, int64(i+1))
		shop.SetPricesBatch(cross(cur), currency, "equipment", "2:15|3:20")
		shop.SetPrice(cross(cur), currency, "equipment", 2, 0)
		uassert.Equal(t, 2, shop.ListPrices(currency, "equipment", 0, 100).Total)
	}
	for i, currency := range []string{"gnot", "abt", "msm"} {
		uassert.Equal(t, int64(i+1), shop.GetPrice(currency, "equipment", 1))
		uassert.Equal(t, int64(0), shop.GetPrice(currency, "equipment", 2))
	}
	shop.RemoveToken(cross(cur), "gno.land/r/akkadia/beta/abt")
	uassert.AbortsWithMessage(t, cur, "unsupported shop token", func() {
		shop.SetPrice(cross(cur), "abt", "equipment", 1, 20)
	})
	shop.ClearPrices(cross(cur))
	shop.AddToken(cross(cur), "gno.land/r/akkadia/beta/abt")
	for _, currency := range []string{"gnot", "abt", "msm"} {
		uassert.Equal(t, int64(0), shop.GetPrice(currency, "equipment", 1))
		uassert.Equal(t, 0, shop.ListPrices(currency, "equipment", 0, 100).Total)
	}
}

func TestPurchaseFee(cur realm, t *testing.T) {
	setupShop(cur)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	shop.SetPaused(cross(cur), true)
	uassert.True(t, shop.IsPaused())
	shop.SetPurchaseFee(cross(cur), 1000000)
	uassert.AbortsWithMessage(t, cur, "negative purchase fee", func() { shop.SetPurchaseFee(cross(cur), -1) })
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	uassert.AbortsWithMessage(t, cur, "attached coins not allowed", func() { shop.SetPurchaseFee(cross(cur), 0) })
	uassert.AbortsWithMessage(t, cur, "attached coins not allowed", func() { shop.SetPaused(cross(cur), false) })
	testing.SetOriginSend(chain.Coins{})
	uassert.Equal(t, int64(1000000), shop.GetPurchaseFee())
	shop.SetPrice(cross(cur), "gnot", "equipment", 1, 5)
	shop.SetPrice(cross(cur), "gnot", "equipment", 2, 9223372036854775807)
	shop.SetPrice(cross(cur), "msm", "equipment", 1, 5)
	uassert.AbortsWithMessage(t, cur, "shop is paused", func() { shop.BuyEquipment(cross(cur), "gnot", 1, 5) })
	shop.SetPaused(cross(cur), false)
	uassert.False(t, shop.IsPaused())
	uassert.AbortsWithMessage(t, cur, "payment amount overflow", func() { shop.BuyEquipment(cross(cur), "gnot", 2, 9223372036854775807) })
	testing.SetOriginCaller(buyer)
	testing.SetRealm(testing.NewUserRealm(buyer))
	uassert.AbortsWithMessage(t, cur, "admin access required", func() { shop.SetPurchaseFee(cross(cur), 0) })
	uassert.AbortsWithMessage(t, cur, "admin access required", func() { shop.SetPaused(cross(cur), true) })
	for _, currency := range []string{"msm", "gnot"} {
		required := int64(1000000)
		if currency == "gnot" {
			required += 5
		}
		for _, coins := range []chain.Coins{{}, {{"ugnot", required - 1}}, {{"ugnot", required + 1}}, {{"other", required}}, {{"other", 1}, {"ugnot", required}}} {
			testing.SetOriginSend(coins)
			uassert.AbortsWithMessage(t, cur, "exact payment required", func() { shop.BuyEquipment(cross(cur), currency, 1, 5) })
		}
	}
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000005}})
	id := shop.BuyEquipment(cross(cur), "gnot", 1, 5)
	uassert.Equal(t, buyer, equipment.OwnerOf(id))
}
