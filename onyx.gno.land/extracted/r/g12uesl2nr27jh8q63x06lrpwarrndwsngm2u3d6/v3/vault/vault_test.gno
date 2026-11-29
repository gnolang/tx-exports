package vault

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	charlie = testutils.TestAddress("charlie")
)

func expectPanic(t *testing.T, expected string, fn func()) {
	t.Helper()
	r := revive(fn)
	uassert.True(t, r != nil, "expected panic: "+expected)
	if expected != "" && r != nil {
		uassert.Equal(t, r.(string), expected)
	}
}

func TestVaultProtocolLifecycleAndBanker(cur realm, t *testing.T) {
	b := banker.NewReadonlyBanker()
	pkgAddr := chain.PackageAddress("gno.land/r/g12uesl2nr27jh8q63x06lrpwarrndwsngm2u3d6/v3/vault")
	testing.IssueCoins(pkgAddr, chain.NewCoins(chain.NewCoin("ugnot", 100000000)))

	// 1. Alice registers a standard public document
	testing.SetRealm(testing.NewUserRealm(alice))
	fp1 := "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
	doc1 := "invoice-101.pdf"

	res := RegisterInvoice(cross(cur), fp1, doc1)
	uassert.Equal(t, res, "SUCCESS: registered "+fp1)
	uassert.True(t, HasRecord(fp1))
	uassert.Equal(t, GetCount(), int64(1))

	// Verify standard render
	renderedCert := Render("verify/" + fp1)
	uassert.True(t, len(renderedCert) > 0)

	// Stranger cannot accept or pay a public record (Recipient == "")
	testing.SetRealm(testing.NewUserRealm(charlie))
	expectPanic(t, "public proof records without a designated recipient cannot be accepted", func() {
		AcceptInvoice(cross(cur), fp1)
	})
	expectPanic(t, "public proof records without a designated recipient cannot be paid", func() {
		PayInvoice(cross(cur), fp1)
	})

	// 2. Alice issues a commercial invoice to Bob for 15 GNOT (15,000,000 ugnot)
	testing.SetRealm(testing.NewUserRealm(alice))
	fp2 := "1111111111111111111111111111111111111111111111111111111111111111"
	doc2 := "invoice-bob-consulting.pdf"
	amountUgnot := int64(15000000)
	dueDate := int64(1800000000)

	issueRes := IssueInvoice(cross(cur), fp2, doc2, bob.String(), amountUgnot, dueDate)
	uassert.Equal(t, issueRes, "SUCCESS: registered "+fp2)
	uassert.Equal(t, GetCount(), int64(2))
	uassert.Equal(t, GetUserInvoiceCount(alice.String(), true), 2)
	uassert.Equal(t, GetUserInvoiceCount(bob.String(), false), 1)

	// Pay before Accept fails
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", amountUgnot)))
	expectPanic(t, "invoice must be ACCEPTED before payment (current: ISSUED)", func() {
		PayInvoice(cross(cur), fp2)
	})

	// 3. Bob accepts the invoice
	testing.SetOriginSend(chain.Coins{})
	acceptRes := AcceptInvoice(cross(cur), fp2)
	uassert.Equal(t, acceptRes, "SUCCESS: accepted "+fp2)

	// Void after Accept fails
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPanic(t, "can only void ISSUED invoices (current: ACCEPTED)", func() {
		VoidInvoice(cross(cur), fp2, "too late")
	})

	// Pay with 0 coins fails
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "insufficient ugnot sent: got 0, need 15000000", func() {
		PayInvoice(cross(cur), fp2)
	})

	// 4. Bob overpays (20 GNOT for a 15 GNOT invoice) -> Alice receives 15 GNOT, Bob gets 5 GNOT refunded
	aliceBefore := b.GetCoin(alice, "ugnot")
	bobBefore := b.GetCoin(bob, "ugnot")
	overpay := int64(20000000)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", overpay)))
	payRes := PayInvoice(cross(cur), fp2)
	uassert.Equal(t, payRes, "SUCCESS: paid "+fp2)
	uassert.Equal(t, GetTotalSettled(), amountUgnot)
	uassert.Equal(t, b.GetCoin(alice, "ugnot"), aliceBefore+amountUgnot)
	uassert.Equal(t, b.GetCoin(bob, "ugnot"), bobBefore+int64(5000000))

	// Dispute after Paid fails
	expectPanic(t, "cannot dispute invoice in status: PAID", func() {
		DisputeInvoice(cross(cur), fp2, "too late")
	})

	// 5. Test User Portfolio & Stats rendering
	uassert.True(t, len(Render("u/"+alice.String())) > 0)
	uassert.True(t, len(Render("u/"+bob.String())) > 0)
	uassert.True(t, len(Render("stats")) > 0)

	// 6. Test Voiding an ISSUED invoice
	testing.SetRealm(testing.NewUserRealm(alice))
	fp3 := "2222222222222222222222222222222222222222222222222222222222222222"
	IssueInvoice(cross(cur), fp3, "invoice-void-test.pdf", charlie.String(), 5000000, 0)
	voidRes := VoidInvoice(cross(cur), fp3, "cancelled by client agreement")
	uassert.Equal(t, voidRes, "SUCCESS: voided "+fp3)

	// 7. Test Dispute flow on ISSUED invoice
	fp4 := "3333333333333333333333333333333333333333333333333333333333333333"
	IssueInvoice(cross(cur), fp4, "invoice-dispute.pdf", charlie.String(), 2000000, 0)
	testing.SetRealm(testing.NewUserRealm(charlie))
	disputeRes := DisputeInvoice(cross(cur), fp4, "incorrect milestone calculation")
	uassert.Equal(t, disputeRes, "SUCCESS: disputed "+fp4)
}
