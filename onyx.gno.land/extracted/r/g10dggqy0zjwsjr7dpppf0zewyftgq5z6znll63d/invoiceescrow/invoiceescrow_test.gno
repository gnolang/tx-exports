package invoiceescrow

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	merchant = testutils.TestAddress("merchant")
	payer    = testutils.TestAddress("payer")
	other    = testutils.TestAddress("other")
)

func TestOpenAndPay(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(merchant))
	id := Open(cross(cur), "Logo design", 5_000_000)

	inv, ok := Get(id)
	uassert.True(t, ok)
	uassert.Equal(t, int64(5_000_000), inv.Amount)
	uassert.Equal(t, merchant, inv.Merchant)
	uassert.False(t, inv.Paid)

	testing.SetRealm(testing.NewUserRealm(payer))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 5_000_000)})
	Pay(cross(cur), id)

	inv, _ = Get(id)
	uassert.True(t, inv.Paid)
	uassert.Equal(t, payer, inv.Payer)
}

func TestCancelKeepsStatus(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(merchant))
	id := Open(cross(cur), "Cancelled one", 1_000_000)
	Cancel(cross(cur), id)

	inv, _ := Get(id)
	uassert.True(t, inv.Cancelled)
	uassert.False(t, inv.Paid)
}

func TestOutstandingCountsOpenOnly(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(merchant))
	before := Outstanding()
	open := Open(cross(cur), "Counted", 3_000_000)
	uassert.Equal(t, before+3_000_000, Outstanding())

	Cancel(cross(cur), open)
	uassert.Equal(t, before, Outstanding())
}

func TestGetUnknown(cur realm, t *testing.T) {
	_, ok := Get(9999)
	uassert.False(t, ok)
}

func TestRender(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(merchant))
	Open(cross(cur), "Render me", 2_000_000)
	uassert.True(t, len(Render("")) > 0)
	uassert.True(t, len(Render("open")) > 0)
	uassert.True(t, len(Render("about")) > 0)
}
