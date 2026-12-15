package payoutboard

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func setup(cur realm) (poster, worker address) {
	pkgAddr := chain.PackageAddress("gno.land/r/g1vh6vysxmtjgy3ul9suvc2yxp3hu7rewjvv489f/payoutboard")
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100000000}})
	return testutils.TestAddress("poster1"), testutils.TestAddress("worker1")
}

func TestFullFlowPostClaimProofRelease(cur realm, t *testing.T) {
	poster, worker := setup(cur)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000000}})
	id := PostJob(cross(cur), "Write docs", "README for payout board", 72)
	uassert.Equal(t, 1, id)

	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimJob(cross(cur), id)
	SubmitProof(cross(cur), id, "https://example.com/proof")

	testing.SetRealm(testing.NewUserRealm(poster))
	ReleasePay(cross(cur), id)
	_, paid := Stats()
	uassert.Equal(t, int64(5000000), paid)
	// double release must fail
	uassert.AbortsWithMessage(t, cur, "proof not submitted yet", func() { ReleasePay(cross(cur), id) })
}

func TestPosterCannotClaimOwnJob(cur realm, t *testing.T) {
	poster, _ := setup(cur)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	id := PostJob(cross(cur), "Job", "", 24)
	uassert.AbortsWithMessage(t, cur, "poster cannot claim own job", func() { ClaimJob(cross(cur), id) })
}

func TestOnlyWorkerSubmitsProof(cur realm, t *testing.T) {
	poster, worker := setup(cur)
	stranger := testutils.TestAddress("stranger1")
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	id := PostJob(cross(cur), "Job", "", 24)
	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimJob(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "only the worker can submit proof", func() { SubmitProof(cross(cur), id, "x") })
}

func TestRefundBeforeDeadlineFails(cur realm, t *testing.T) {
	poster, _ := setup(cur)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	id := PostJob(cross(cur), "Job", "", 24)
	uassert.AbortsWithMessage(t, cur, "deadline not reached", func() { Refund(cross(cur), id) })
}

func TestPostJobRejectsNoEscrow(cur realm, t *testing.T) {
	poster, _ := setup(cur)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "send exactly one ugnot amount as escrow", func() {
		PostJob(cross(cur), "Job", "", 24)
	})
}

func TestRenderBoard(cur realm, t *testing.T) {
	poster, _ := setup(cur)
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{"ugnot", 2000}})
	id := PostJob(cross(cur), "Design logo", "tavern style", 48)
	board := Render("")
	uassert.True(t, len(board) > 0)
	detail := Render("1")
	uassert.True(t, len(detail) > 0)
	uassert.Equal(t, "# 404\n\nUnknown job ID.", Render("999"))
	_ = id
}
