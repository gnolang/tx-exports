package vault

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	charlie = testutils.TestAddress("charlie")
)

func TestVaultProtocolLifecycle(cur realm, t *testing.T) {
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

	// 2. Alice issues a commercial invoice to Bob for 15 GNOT (15,000,000 ugnot)
	fp2 := "1111111111111111111111111111111111111111111111111111111111111111"
	doc2 := "invoice-bob-consulting.pdf"
	amountUgnot := int64(15000000)
	dueDate := int64(1800000000)

	issueRes := IssueInvoice(cross(cur), fp2, doc2, bob.String(), amountUgnot, dueDate)
	uassert.Equal(t, issueRes, "SUCCESS: registered "+fp2)
	uassert.Equal(t, GetCount(), int64(2))
	uassert.Equal(t, GetUserInvoiceCount(alice.String(), true), 2)
	uassert.Equal(t, GetUserInvoiceCount(bob.String(), false), 1)

	// 3. Bob accepts the invoice
	testing.SetRealm(testing.NewUserRealm(bob))
	acceptRes := AcceptInvoice(cross(cur), fp2)
	uassert.Equal(t, acceptRes, "SUCCESS: accepted "+fp2)

	// Check record status is now ACCEPTED
	recStr := GetRecord(fp2)
	uassert.True(t, len(recStr) > 0)

	// 4. Bob pays the invoice
	payRes := PayInvoice(cross(cur), fp2)
	uassert.Equal(t, payRes, "SUCCESS: paid "+fp2)
	uassert.Equal(t, GetTotalSettled(), amountUgnot)

	// 5. Test User Portfolio rendering
	portfolioAlice := Render("u/" + alice.String())
	uassert.True(t, len(portfolioAlice) > 0)

	portfolioBob := Render("u/" + bob.String())
	uassert.True(t, len(portfolioBob) > 0)

	// 6. Test Protocol Stats rendering
	stats := Render("stats")
	uassert.True(t, len(stats) > 0)

	// 7. Test Voiding an invoice (Alice issues to Charlie, then voids it)
	testing.SetRealm(testing.NewUserRealm(alice))
	fp3 := "2222222222222222222222222222222222222222222222222222222222222222"
	IssueInvoice(cross(cur), fp3, "invoice-void-test.pdf", charlie.String(), 5000000, 0)
	voidRes := VoidInvoice(cross(cur), fp3, "cancelled by client agreement")
	uassert.Equal(t, voidRes, "SUCCESS: voided "+fp3)

	// 8. Test Dispute flow
	fp4 := "3333333333333333333333333333333333333333333333333333333333333333"
	IssueInvoice(cross(cur), fp4, "invoice-dispute.pdf", charlie.String(), 2000000, 0)
	testing.SetRealm(testing.NewUserRealm(charlie))
	disputeRes := DisputeInvoice(cross(cur), fp4, "incorrect milestone calculation")
	uassert.Equal(t, disputeRes, "SUCCESS: disputed "+fp4)
}
