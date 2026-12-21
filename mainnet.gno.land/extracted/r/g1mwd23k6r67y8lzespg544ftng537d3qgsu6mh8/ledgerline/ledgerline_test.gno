package ledgerline

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Each test uses its own addresses because realm state persists between
// tests in the same package.

func TestCreditAndPaymentFlow(cur realm, t *testing.T) {
	trader := testutils.TestAddress("flow-trader")
	ngozi := testutils.TestAddress("flow-ngozi")

	testing.SetRealm(testing.NewUserRealm(trader))
	OpenShop(cross(cur), "Ada Provisions", "NGN")
	AddCustomer(cross(cur), "mama-ngozi", "Mama Ngozi", ngozi.String())

	id1 := RecordCredit(cross(cur), "mama-ngozi", 45000, "3 bags of rice")
	id2 := RecordCredit(cross(cur), "mama-ngozi", 12000, "groundnut oil")
	uassert.Equal(t, int64(57000), Balance(trader, "mama-ngozi"))

	id3 := RecordPayment(cross(cur), "mama-ngozi", 20000, "part payment")
	uassert.Equal(t, int64(37000), Balance(trader, "mama-ngozi"))
	uassert.True(t, id1 < id2 && id2 < id3)

	// The customer confirms from the linked wallet.
	testing.SetRealm(testing.NewUserRealm(ngozi))
	ConfirmEntry(cross(cur), id1)
	ConfirmEntry(cross(cur), id3)
	uassert.Equal(t, int(Confirmed), int(getEntry(id1).Status))
	uassert.Equal(t, int(Pending), int(getEntry(id2).Status))

	h := CreditHistory(ngozi)
	uassert.Equal(t, 1, h.Shops)
	uassert.Equal(t, int64(45000), h.Borrowed) // only confirmed credit
	uassert.Equal(t, int64(20000), h.Repaid)
	uassert.Equal(t, int64(37000), h.Owed)
	uassert.Equal(t, 2, h.Confirmed)
	uassert.Equal(t, 1, h.Pending)
}

func TestDisputeAndCancel(cur realm, t *testing.T) {
	trader := testutils.TestAddress("dispute-trader")
	bayo := testutils.TestAddress("dispute-bayo")

	testing.SetRealm(testing.NewUserRealm(trader))
	OpenShop(cross(cur), "Bayo Phones", "NGN")
	AddCustomer(cross(cur), "bayo", "Bayo", bayo.String())
	id := RecordCredit(cross(cur), "bayo", 90000, "phone screen")
	uassert.Equal(t, int64(90000), Balance(trader, "bayo"))

	// Disputed entries stop counting.
	testing.SetRealm(testing.NewUserRealm(bayo))
	DisputeEntry(cross(cur), id, "it was 60k")
	uassert.Equal(t, int64(0), Balance(trader, "bayo"))
	uassert.Equal(t, "it was 60k", getEntry(id).Reason)

	// The trader cancels and re-records the right amount.
	testing.SetRealm(testing.NewUserRealm(trader))
	CancelEntry(cross(cur), id)
	fixed := RecordCredit(cross(cur), "bayo", 60000, "phone screen (corrected)")
	uassert.Equal(t, int64(60000), Balance(trader, "bayo"))

	testing.SetRealm(testing.NewUserRealm(bayo))
	uassert.AbortsWithMessage(t, cur, "entry was cancelled", func() { ConfirmEntry(cross(cur), id) })
	ConfirmEntry(cross(cur), fixed)
	// the dispute was settled by cancelling, so it no longer counts against bayo
	h := CreditHistory(bayo)
	uassert.Equal(t, 0, h.Disputed)
	uassert.Equal(t, 1, h.Confirmed)
	uassert.Equal(t, int64(60000), h.Borrowed)
}

func TestAccessControl(cur realm, t *testing.T) {
	trader := testutils.TestAddress("acl-trader")
	cust := testutils.TestAddress("acl-cust")
	stranger := testutils.TestAddress("acl-stranger")

	testing.SetRealm(testing.NewUserRealm(trader))
	OpenShop(cross(cur), "Chika Fabrics", "NGN")
	AddCustomer(cross(cur), "kemi", "Kemi", "")
	id := RecordCredit(cross(cur), "kemi", 5000, "ankara")

	// No wallet linked: nobody can confirm.
	testing.SetRealm(testing.NewUserRealm(cust))
	uassert.AbortsWithMessage(t, cur, "only the customer's linked wallet can do this", func() { ConfirmEntry(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(trader))
	LinkWallet(cross(cur), "kemi", cust.String())
	uassert.AbortsWithMessage(t, cur, "wallet already linked", func() { LinkWallet(cross(cur), "kemi", stranger.String()) })
	// The trader cannot confirm on the customer's behalf.
	uassert.AbortsWithMessage(t, cur, "only the customer's linked wallet can do this", func() { ConfirmEntry(cross(cur), id) })

	// A stranger can neither confirm nor cancel.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "only the customer's linked wallet can do this", func() { ConfirmEntry(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "only the shop can cancel its entries", func() { CancelEntry(cross(cur), id) })
	// A stranger has no shop to record into.
	uassert.AbortsWithMessage(t, cur, "no shop for this address; call OpenShop first", func() { RecordCredit(cross(cur), "kemi", 1, "") })

	testing.SetRealm(testing.NewUserRealm(cust))
	ConfirmEntry(cross(cur), id)
	uassert.Equal(t, int(Confirmed), int(getEntry(id).Status))
}

func TestValidation(cur realm, t *testing.T) {
	trader := testutils.TestAddress("val-trader")
	testing.SetRealm(testing.NewUserRealm(trader))

	uassert.AbortsWithMessage(t, cur, "name is required", func() { OpenShop(cross(cur), "", "NGN") })
	uassert.AbortsWithMessage(t, cur, "currency must be a short code like NGN", func() { OpenShop(cross(cur), "X", "naira") })
	OpenShop(cross(cur), "Val Stores", "")
	uassert.Equal(t, "NGN", getShop(trader).Currency)
	uassert.AbortsWithMessage(t, cur, "shop already open", func() { OpenShop(cross(cur), "Again", "NGN") })

	uassert.AbortsWithMessage(t, cur, "handle may only use a-z, 0-9 and -", func() { AddCustomer(cross(cur), "Mama Ngozi", "x", "") })
	uassert.AbortsWithMessage(t, cur, "invalid wallet address", func() { AddCustomer(cross(cur), "tunde", "Tunde", "not-an-address") })
	uassert.AbortsWithMessage(t, cur, "a shop cannot be its own customer", func() { AddCustomer(cross(cur), "me", "Me", trader.String()) })
	AddCustomer(cross(cur), "tunde", "Tunde", "")
	uassert.AbortsWithMessage(t, cur, "customer already exists", func() { AddCustomer(cross(cur), "tunde", "T", "") })

	uassert.AbortsWithMessage(t, cur, "amount must be positive", func() { RecordCredit(cross(cur), "tunde", 0, "") })
	uassert.AbortsWithMessage(t, cur, "amount must be positive", func() { RecordCredit(cross(cur), "tunde", -5, "") })
	uassert.AbortsWithMessage(t, cur, "unknown customer", func() { RecordCredit(cross(cur), "nobody", 10, "") })
	RecordCredit(cross(cur), "tunde", 1000, "bread")
	uassert.AbortsWithMessage(t, cur, "payment is more than the customer owes", func() { RecordPayment(cross(cur), "tunde", 1001, "") })
	uassert.AbortsWithMessage(t, cur, "unknown entry", func() { CancelEntry(cross(cur), 999999) })
}

func TestRender(cur realm, t *testing.T) {
	trader := testutils.TestAddress("render-trader")
	cust := testutils.TestAddress("render-cust")

	testing.SetRealm(testing.NewUserRealm(trader))
	OpenShop(cross(cur), "Render *Mart*", "NGN")
	AddCustomer(cross(cur), "iya-bose", "Iya Bose", cust.String())
	RecordCredit(cross(cur), "iya-bose", 1250000, "wholesale [beans]")

	home := Render("")
	uassert.True(t, strings.Contains(home, "# Ledgerline"))
	uassert.True(t, strings.Contains(home, "How it works"))

	shop := Render("shop/" + trader.String())
	uassert.True(t, strings.Contains(shop, "₦1,250,000"), shop)
	uassert.True(t, strings.Contains(shop, "Iya Bose"))
	// user text must not inject markdown
	uassert.False(t, strings.Contains(shop, "# Render *Mart*"), shop)

	stmt := Render("shop/" + trader.String() + "/iya-bose")
	uassert.True(t, strings.Contains(stmt, "Statement"))
	uassert.True(t, strings.Contains(stmt, "pending"))

	wallet := Render("wallet/" + cust.String())
	uassert.True(t, strings.Contains(wallet, "Credit history"))

	uassert.True(t, strings.Contains(Render("shop/g1nope"), "Shop not found"))
	uassert.True(t, strings.Contains(Render("wallet/"+trader.String()), "No shop has linked this wallet"))
}

func TestMoney(t *testing.T) {
	uassert.Equal(t, "₦0", money("NGN", 0))
	uassert.Equal(t, "₦999", money("NGN", 999))
	uassert.Equal(t, "₦45,000", money("NGN", 45000))
	uassert.Equal(t, "-₦1,000,000", money("NGN", -1000000))
	uassert.Equal(t, "KSh 1,200", money("KES", 1200))
	uassert.Equal(t, "USD 12", money("USD", 12))
}
