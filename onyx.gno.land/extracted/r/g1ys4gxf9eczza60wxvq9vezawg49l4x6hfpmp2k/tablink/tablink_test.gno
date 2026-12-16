package tablink

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"
)

var (
	seller = address("g1seller00000000000000000000000000000000")
	buyer  = address("g1buyer000000000000000000000000000000000")
	other  = address("g1other000000000000000000000000000000000")
)

func reset() {
	invoices = map[int]*Invoice{}
	contributions = map[string]int64{}
	nextID = 1
	escrowTotal = 0
	paidCount = 0
	releasedTotal = 0
	refundedTotal = 0
}

func as(cur realm, who address, send int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	if send > 0 {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, send)))
	} else {
		testing.SetOriginSend(nil)
	}
}

func mustPanic(t *testing.T, name string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("%s: expected panic, got success", name)
	}
}

func fundRealm() {
	pkgAddr := chain.PackageAddress("gno.land/r/g1ys4gxf9eczza60wxvq9vezawg49l4x6hfpmp2k/tablink")
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin(Denom, 100000000)))
}

func balance(who address) int64 {
	return banker.NewReadonlyBanker().GetCoin(who, Denom)
}

func TestFullFlowPaidThenRelease(cur realm, t *testing.T) {
	reset()
	fundRealm()
	as(cur, seller, 0)
	id := CreateInvoice(cross(cur), "2x coffee", 500000, 86400, "")
	if id != 1 {
		t.Fatalf("id=%d want 1", id)
	}
	as(cur, buyer, 500000)
	if paid := Pay(cross(cur), id); paid != 500000 {
		t.Fatalf("paid=%d", paid)
	}
	if invoices[id].Status != StatusPaid {
		t.Fatalf("status=%s want PAID", invoices[id].Status)
	}
	before := balance(seller)
	as(cur, seller, 0)
	if got := Release(cross(cur), id); got != 500000 {
		t.Fatalf("release=%d", got)
	}
	if balance(seller)-before != 500000 {
		t.Fatalf("seller balance delta=%d", balance(seller)-before)
	}
	as(cur, seller, 0)
	mustPanic(t, "double release", func() { Release(cross(cur), id) })
}

func TestPartialPaymentsAccumulate(cur realm, t *testing.T) {
	reset()
	fundRealm()
	as(cur, seller, 0)
	id := CreateInvoice(cross(cur), "team lunch", 1000000, 86400, "")
	as(cur, buyer, 400000)
	Pay(cross(cur), id)
	if invoices[id].Status != StatusOpen {
		t.Fatalf("status=%s want OPEN after partial", invoices[id].Status)
	}
	as(cur, other, 600000)
	Pay(cross(cur), id)
	if invoices[id].Status != StatusPaid || invoices[id].Payers != 2 {
		t.Fatalf("status=%s payers=%d", invoices[id].Status, invoices[id].Payers)
	}
}

func TestOverpayAborts(cur realm, t *testing.T) {
	reset()
	as(cur, seller, 0)
	id := CreateInvoice(cross(cur), "book", 100000, 86400, "")
	as(cur, buyer, 100001)
	mustPanic(t, "overpay", func() { Pay(cross(cur), id) })
	as(cur, buyer, 60000)
	Pay(cross(cur), id)
	as(cur, buyer, 40001)
	mustPanic(t, "overpay remaining", func() { Pay(cross(cur), id) })
}

func TestDesignatedBuyerOnly(cur realm, t *testing.T) {
	reset()
	as(cur, seller, 0)
	id := CreateInvoice(cross(cur), "freelance logo", 2000000, 86400, string(buyer))
	as(cur, other, 2000000)
	mustPanic(t, "wrong payer", func() { Pay(cross(cur), id) })
	as(cur, buyer, 2000000)
	Pay(cross(cur), id)
	if invoices[id].Status != StatusPaid {
		t.Fatalf("status=%s", invoices[id].Status)
	}
}

func TestSellerCannotPayOwnAndReleaseGuards(cur realm, t *testing.T) {
	reset()
	fundRealm()
	as(cur, seller, 0)
	id := CreateInvoice(cross(cur), "x", 1000, 86400, "")
	as(cur, seller, 1000)
	mustPanic(t, "seller pays own", func() { Pay(cross(cur), id) })
	as(cur, seller, 0)
	mustPanic(t, "release unpaid", func() { Release(cross(cur), id) })
	as(cur, buyer, 1000)
	Pay(cross(cur), id)
	as(cur, buyer, 0)
	mustPanic(t, "non-seller release", func() { Release(cross(cur), id) })
}

func TestExpiryRefundPerPayer(cur realm, t *testing.T) {
	reset()
	fundRealm()
	as(cur, seller, 0)
	id := CreateInvoice(cross(cur), "group gift", 1000000, 3600, "")
	as(cur, buyer, 300000)
	Pay(cross(cur), id)
	as(cur, other, 200000)
	Pay(cross(cur), id)
	as(cur, buyer, 0)
	mustPanic(t, "refund before expiry", func() { Refund(cross(cur), id) })
	invoices[id].ExpiresAt = time.Now().Unix() - 1
	as(cur, buyer, 100000)
	mustPanic(t, "pay after expiry", func() { Pay(cross(cur), id) })
	bBefore, oBefore := balance(buyer), balance(other)
	as(cur, buyer, 0)
	if got := Refund(cross(cur), id); got != 300000 {
		t.Fatalf("refund=%d", got)
	}
	as(cur, buyer, 0)
	mustPanic(t, "double refund", func() { Refund(cross(cur), id) })
	as(cur, other, 0)
	Refund(cross(cur), id)
	if balance(buyer)-bBefore != 300000 || balance(other)-oBefore != 200000 {
		t.Fatalf("refund balances wrong")
	}
	if invoices[id].Status != StatusRefunded {
		t.Fatalf("status=%s want REFUNDED", invoices[id].Status)
	}
	if escrowTotal != 0 {
		t.Fatalf("escrow=%d want 0", escrowTotal)
	}
}

func TestCancelRules(cur realm, t *testing.T) {
	reset()
	as(cur, seller, 0)
	id := CreateInvoice(cross(cur), "mistake", 1000, 86400, "")
	as(cur, buyer, 0)
	mustPanic(t, "non-seller cancel", func() { Cancel(cross(cur), id) })
	as(cur, seller, 0)
	Cancel(cross(cur), id)
	as(cur, buyer, 1000)
	mustPanic(t, "pay cancelled", func() { Pay(cross(cur), id) })

	as(cur, seller, 0)
	id2 := CreateInvoice(cross(cur), "has payment", 1000, 86400, "")
	as(cur, buyer, 500)
	Pay(cross(cur), id2)
	as(cur, seller, 0)
	mustPanic(t, "cancel with payments", func() { Cancel(cross(cur), id2) })
}

func TestCreateValidation(cur realm, t *testing.T) {
	reset()
	as(cur, seller, 0)
	mustPanic(t, "empty item", func() { CreateInvoice(cross(cur), " ", 1000, 86400, "") })
	mustPanic(t, "zero amount", func() { CreateInvoice(cross(cur), "x", 0, 86400, "") })
	mustPanic(t, "short expiry", func() { CreateInvoice(cross(cur), "x", 1000, 10, "") })
	mustPanic(t, "bad buyer", func() { CreateInvoice(cross(cur), "x", 1000, 86400, "notanaddress") })
	as(cur, seller, 1000)
	mustPanic(t, "coins attached", func() { CreateInvoice(cross(cur), "x", 1000, 86400, "") })
}

func TestRenderAndStats(cur realm, t *testing.T) {
	reset()
	if !strings.Contains(Render(""), "No invoices yet") {
		t.Fatalf("empty board render")
	}
	as(cur, seller, 0)
	id := CreateInvoice(cross(cur), "#hack | pipe", 1500000, 86400, "")
	board := Render("")
	if !strings.Contains(board, "TabLink") || !strings.Contains(board, "1.5 GNOT") {
		t.Fatalf("board missing data:\n%s", board)
	}
	if strings.Contains(board, "| #hack | pipe |") {
		t.Fatalf("item not escaped:\n%s", board)
	}
	detail := Render("invoice/1")
	if !strings.Contains(detail, "OPEN") || !strings.Contains(detail, "Pay(1)") {
		t.Fatalf("detail:\n%s", detail)
	}
	if !strings.Contains(Render("help"), "CreateInvoice") {
		t.Fatalf("help render")
	}
	if !strings.Contains(GetInvoice(id), "status=OPEN") {
		t.Fatalf("GetInvoice: %s", GetInvoice(id))
	}
	if !strings.Contains(Stats(), "invoices=1") {
		t.Fatalf("Stats: %s", Stats())
	}
}
