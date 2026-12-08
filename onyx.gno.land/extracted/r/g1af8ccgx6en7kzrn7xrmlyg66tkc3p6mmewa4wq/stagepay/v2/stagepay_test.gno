package stagepay

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	client  = testutils.TestAddress("client")
	worker  = testutils.TestAddress("worker")
	arbiter = testutils.TestAddress("arbiter")
	someone = testutils.TestAddress("someone")
	pkgAddr = chain.PackageAddress("gno.land/r/g1af8ccgx6en7kzrn7xrmlyg66tkc3p6mmewa4wq/stagepay/v2")
)

func reset() {
	deals = avl.NewTree()
	byUser = avl.NewTree()
	lastID = 0
	escrowed = 0
	paidOut = 0
	refunded = 0
}

func bal(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, denom)
}

// fund simulates the envelope of a `maketx call -send`: the chain moves
// the coins into the realm address before the call runs. The caller is set
// with testing.SetRealm in the test body, since it applies per frame.
func fund(amount int64) {
	coins := chain.Coins{chain.NewCoin(denom, amount)}
	testing.IssueCoins(pkgAddr, coins)
	testing.SetOriginSend(coins)
}

const stdMs = "Sketches:2000000,Final files:3000000"

func arb(with bool) address {
	if with {
		return arbiter
	}
	return ""
}

// escrowCovered checks the realm holds at least what it still owes.
func escrowCovered(t *testing.T, before int64) {
	t.Helper()
	uassert.True(t, bal(pkgAddr)-before >= escrowed, "realm balance must cover escrow")
}

func TestHappyPath(cur realm, t *testing.T) {
	reset()
	base := bal(pkgAddr)
	w0 := bal(worker)

	fund(5_000_000)
	testing.SetRealm(testing.NewUserRealm(client))
	id := OpenDeal(cross(cur), worker, arb(false), "Logo design", stdMs, 60, 1440)
	uassert.Equal(t, 1, id)
	uassert.Equal(t, int64(5_000_000), Escrowed())
	st, ms := DealStatus(id)
	uassert.Equal(t, DealOpen, st)
	uassert.Equal(t, 2, len(ms))

	testing.SetRealm(testing.NewUserRealm(worker))
	Accept(cross(cur), id)
	Submit(cross(cur), id, 0, "sketches.pdf uploaded")

	testing.SetRealm(testing.NewUserRealm(client))
	Approve(cross(cur), id, 0)
	uassert.Equal(t, w0+2_000_000, bal(worker))
	uassert.Equal(t, int64(3_000_000), Escrowed())
	escrowCovered(t, base)

	testing.SetRealm(testing.NewUserRealm(worker))
	Submit(cross(cur), id, 1, "final files")
	testing.SetRealm(testing.NewUserRealm(client))
	Approve(cross(cur), id, 1)
	uassert.Equal(t, w0+5_000_000, bal(worker))
	uassert.Equal(t, int64(0), Escrowed())
	st, ms = DealStatus(id)
	uassert.Equal(t, DealCompleted, st)
	uassert.Equal(t, MsPaid, ms[0])
	uassert.Equal(t, MsPaid, ms[1])
	e, p, r := Totals()
	uassert.Equal(t, int64(0), e)
	uassert.Equal(t, int64(5_000_000), p)
	uassert.Equal(t, int64(0), r)

	// no double payment
	uassert.AbortsContains(t, cur, "deal is completed, not active", func() { Approve(cross(cur), id, 1) })
	uassert.AbortsContains(t, cur, "deal is completed, not active", func() { Approve(cross(cur), id, 0) })
}

func TestOpenValidation(cur realm, t *testing.T) {
	reset()
	cases := []struct {
		name   string
		worker address
		arb    address
		title  string
		ms     string
		review int
		dl     int
		send   int64
		want   string
	}{
		{"wrong amount", worker, "", "Job", "A:100", 5, 60, 99, "add up to 100ugnot but 99ugnot"},
		{"self worker", client, "", "Job", "A:100", 5, 60, 100, "must be different"},
		{"bad worker", address("nope"), "", "Job", "A:100", 5, 60, 100, "invalid worker"},
		{"arbiter is client", worker, client, "Job", "A:100", 5, 60, 100, "third party"},
		{"arbiter is worker", worker, worker, "Job", "A:100", 5, 60, 100, "third party"},
		{"bad arbiter", worker, address("x"), "Job", "A:100", 5, 60, 100, "invalid arbiter"},
		{"empty title", worker, "", "  ", "A:100", 5, 60, 100, "title must be"},
		{"no milestones", worker, "", "Job", "", 5, 60, 100, "at least one milestone"},
		{"no amount", worker, "", "Job", "A", 5, 60, 100, "must be Title:amount"},
		{"zero amount", worker, "", "Job", "A:0", 5, 60, 100, "positive ugnot"},
		{"negative amount", worker, "", "Job", "A:-5", 5, 60, 100, "positive ugnot"},
		{"text amount", worker, "", "Job", "A:lots", 5, 60, 100, "positive ugnot"},
		{"empty ms title", worker, "", "Job", ":100", 5, 60, 100, "titles must be"},
		{"too many", worker, "", "Job", "a:1,b:1,c:1,d:1,e:1,f:1,g:1,h:1,i:1,j:1,k:1", 5, 60, 11, "at most 10"},
		{"review zero", worker, "", "Job", "A:100", 0, 60, 100, "reviewMins"},
		{"review too long", worker, "", "Job", "A:100", 50000, 60, 100, "reviewMins"},
		{"deadline zero", worker, "", "Job", "A:100", 5, 0, 100, "deadlineMins"},
	}
	for _, c := range cases {
		fund(c.send)
		testing.SetRealm(testing.NewUserRealm(client))
		uassert.AbortsContains(t, cur, c.want, func() {
			OpenDeal(cross(cur), c.worker, c.arb, c.title, c.ms, c.review, c.dl)
		}, c.name)
	}
	uassert.Equal(t, 0, DealCount())

	// wrong denom
	testing.SetRealm(testing.NewUserRealm(client))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("uatom", 100)})
	uassert.AbortsContains(t, cur, "send exactly 100ugnot", func() {
		OpenDeal(cross(cur), worker, "", "Job", "A:100", 5, 60)
	})
	// nothing sent
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(client))
	uassert.AbortsContains(t, cur, "send exactly", func() {
		OpenDeal(cross(cur), worker, "", "Job", "A:100", 5, 60)
	})
	// called through another realm: the envelope never reached us
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/proxy"))
	testing.SetOriginSend(chain.Coins{chain.NewCoin(denom, 100)})
	uassert.AbortsContains(t, cur, "called directly", func() {
		OpenDeal(cross(cur), worker, "", "Job", "A:100", 5, 60)
	})
	uassert.Equal(t, 0, DealCount())
	uassert.Equal(t, int64(0), Escrowed())
}

func TestCancelBeforeAccept(cur realm, t *testing.T) {
	reset()
	c0 := bal(client)
	fund(5_000_000)
	testing.SetRealm(testing.NewUserRealm(client))
	id := OpenDeal(cross(cur), worker, arb(false), "Logo design", stdMs, 60, 1440)

	testing.SetRealm(testing.NewUserRealm(someone))
	uassert.AbortsContains(t, cur, "only the client", func() { Cancel(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsContains(t, cur, "only the client", func() { Cancel(cross(cur), id) })
	uassert.AbortsContains(t, cur, "not active", func() { Submit(cross(cur), id, 0, "early") })

	testing.SetRealm(testing.NewUserRealm(client))
	Cancel(cross(cur), id)
	uassert.Equal(t, c0+5_000_000, bal(client))
	uassert.Equal(t, int64(0), Escrowed())
	st, ms := DealStatus(id)
	uassert.Equal(t, DealCancelled, st)
	uassert.Equal(t, MsRefunded, ms[0])

	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsContains(t, cur, "not open", func() { Accept(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(client))
	uassert.AbortsContains(t, cur, "only a deal", func() { Cancel(cross(cur), id) })
}

func TestCannotCancelAfterAccept(cur realm, t *testing.T) {
	reset()
	fund(5_000_000)
	testing.SetRealm(testing.NewUserRealm(client))
	id := OpenDeal(cross(cur), worker, arb(false), "Logo design", stdMs, 60, 1440)
	testing.SetRealm(testing.NewUserRealm(someone))
	uassert.AbortsContains(t, cur, "only the worker", func() { Accept(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(worker))
	Accept(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(client))
	uassert.AbortsContains(t, cur, "only a deal", func() { Cancel(cross(cur), id) })
}

func TestRolesAndIndexes(cur realm, t *testing.T) {
	reset()
	fund(5_000_000)
	testing.SetRealm(testing.NewUserRealm(client))
	id := OpenDeal(cross(cur), worker, arb(false), "Logo design", stdMs, 60, 1440)
	testing.SetRealm(testing.NewUserRealm(worker))
	Accept(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(client))
	uassert.AbortsContains(t, cur, "only the worker", func() { Submit(cross(cur), id, 0, "x") })
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsContains(t, cur, "only the client", func() { Approve(cross(cur), id, 0) })
	uassert.AbortsContains(t, cur, "has no milestone 2", func() { Submit(cross(cur), id, 2, "x") })
	uassert.AbortsContains(t, cur, "has no milestone -1", func() { Submit(cross(cur), id, -1, "x") })
	uassert.AbortsContains(t, cur, "deal 9 not found", func() { Accept(cross(cur), 9) })
	Submit(cross(cur), id, 0, "x")
	uassert.AbortsContains(t, cur, "not pending", func() { Submit(cross(cur), id, 0, "again") })
}

func TestEarlyApproval(cur realm, t *testing.T) {
	reset()
	w0 := bal(worker)
	fund(5_000_000)
	testing.SetRealm(testing.NewUserRealm(client))
	id := OpenDeal(cross(cur), worker, arb(false), "Logo design", stdMs, 60, 1440)
	testing.SetRealm(testing.NewUserRealm(worker))
	Accept(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(client))
	Approve(cross(cur), id, 1) // pay a milestone before delivery
	uassert.Equal(t, w0+3_000_000, bal(worker))
	st, ms := DealStatus(id)
	uassert.Equal(t, DealActive, st)
	uassert.Equal(t, MsPending, ms[0])
	uassert.Equal(t, MsPaid, ms[1])
}

func TestRequestChangesAndAutoRelease(cur realm, t *testing.T) {
	reset()
	w0 := bal(worker)
	fund(5_000_000)
	testing.SetRealm(testing.NewUserRealm(client))
	id := OpenDeal(cross(cur), worker, arb(false), "Logo design", stdMs, 60, 1440) // 60 minute review window
	testing.SetRealm(testing.NewUserRealm(worker))
	Accept(cross(cur), id)
	Submit(cross(cur), id, 0, "v1")

	testing.SetRealm(testing.NewUserRealm(client))
	RequestChanges(cross(cur), id, 0, "colors are off")
	_, ms := DealStatus(id)
	uassert.Equal(t, MsPending, ms[0])
	uassert.AbortsContains(t, cur, "only a submitted", func() { RequestChanges(cross(cur), id, 0, "again") })
	testing.SetRealm(testing.NewUserRealm(someone))
	uassert.AbortsContains(t, cur, "not waiting for review", func() { ReleaseAfterReview(cross(cur), id, 0) })

	testing.SetRealm(testing.NewUserRealm(worker))
	Submit(cross(cur), id, 0, "v2")
	uassert.AbortsContains(t, cur, "only the client", func() { RequestChanges(cross(cur), id, 0, "x") })
	uassert.AbortsContains(t, cur, "review window is still open", func() { ReleaseAfterReview(cross(cur), id, 0) })

	testing.SkipHeights(30 * 12) // 5s blocks
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsContains(t, cur, "review window is still open", func() { ReleaseAfterReview(cross(cur), id, 0) })

	testing.SkipHeights(31 * 12) // anyone can trigger the release // 5s blocks
	testing.SetRealm(testing.NewUserRealm(someone))
	ReleaseAfterReview(cross(cur), id, 0)
	uassert.Equal(t, w0+2_000_000, bal(worker))
	_, ms = DealStatus(id)
	uassert.Equal(t, MsPaid, ms[0])
	uassert.Equal(t, int64(3_000_000), Escrowed())
	uassert.True(t, strings.Contains(Render("deal/1"), "Review window ended with no decision"))
}

func TestDisputeAndResolve(cur realm, t *testing.T) {
	reset()
	w0, c0 := bal(worker), bal(client)
	fund(5_000_000)
	testing.SetRealm(testing.NewUserRealm(client))
	id := OpenDeal(cross(cur), worker, arb(true), "Logo design", stdMs, 60, 1440)
	testing.SetRealm(testing.NewUserRealm(worker))
	Accept(cross(cur), id)
	Submit(cross(cur), id, 1, "final files")

	testing.SetRealm(testing.NewUserRealm(someone))
	uassert.AbortsContains(t, cur, "only the client or the worker", func() { Dispute(cross(cur), id, 1, "x") })
	testing.SetRealm(testing.NewUserRealm(client))
	Dispute(cross(cur), id, 1, "missing vector files")
	_, ms := DealStatus(id)
	uassert.Equal(t, MsDisputed, ms[1])

	// a dispute stops the review clock
	testing.SkipHeights(120 * 12) // 5s blocks
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsContains(t, cur, "not waiting for review", func() { ReleaseAfterReview(cross(cur), id, 1) })
	uassert.AbortsContains(t, cur, "only the arbiter", func() { Resolve(cross(cur), id, 1, 100) })
	testing.SetRealm(testing.NewUserRealm(client))
	uassert.AbortsContains(t, cur, "cannot be approved", func() { Approve(cross(cur), id, 1) })

	testing.SetRealm(testing.NewUserRealm(arbiter))
	uassert.AbortsContains(t, cur, "between 0 and 100", func() { Resolve(cross(cur), id, 1, 101) })
	uassert.AbortsContains(t, cur, "between 0 and 100", func() { Resolve(cross(cur), id, 1, -1) })
	uassert.AbortsContains(t, cur, "not disputed", func() { Resolve(cross(cur), id, 0, 50) })
	Resolve(cross(cur), id, 1, 60)
	uassert.Equal(t, w0+1_800_000, bal(worker))
	uassert.Equal(t, c0+1_200_000, bal(client))
	_, ms = DealStatus(id)
	uassert.Equal(t, MsSplit, ms[1])
	uassert.AbortsContains(t, cur, "not disputed", func() { Resolve(cross(cur), id, 1, 60) })

	// the worker can dispute an undelivered milestone too; arbiter refunds it all
	testing.SetRealm(testing.NewUserRealm(worker))
	Dispute(cross(cur), id, 0, "client changed the brief")
	testing.SetRealm(testing.NewUserRealm(arbiter))
	Resolve(cross(cur), id, 0, 0)
	uassert.Equal(t, c0+3_200_000, bal(client))
	st, _ := DealStatus(id)
	uassert.Equal(t, DealCompleted, st)
	uassert.Equal(t, int64(0), Escrowed())
}

func TestDisputeNeedsArbiter(cur realm, t *testing.T) {
	reset()
	fund(5_000_000)
	testing.SetRealm(testing.NewUserRealm(client))
	id := OpenDeal(cross(cur), worker, arb(false), "Logo design", stdMs, 60, 1440)
	testing.SetRealm(testing.NewUserRealm(worker))
	Accept(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(client))
	uassert.AbortsContains(t, cur, "no arbiter", func() { Dispute(cross(cur), id, 0, "x") })
}

func TestReclaimAfterDeadline(cur realm, t *testing.T) {
	reset()
	c0, w0 := bal(client), bal(worker)
	fund(5_000_000)
	testing.SetRealm(testing.NewUserRealm(client))
	id := OpenDeal(cross(cur), worker, arb(false), "Logo design", stdMs, 60, 1440) // deadline 1440 minutes
	testing.SetRealm(testing.NewUserRealm(worker))
	Accept(cross(cur), id)
	Submit(cross(cur), id, 0, "sketches")

	testing.SetRealm(testing.NewUserRealm(client))
	uassert.AbortsContains(t, cur, "deadline has not passed", func() { Reclaim(cross(cur), id) })
	testing.SkipHeights(1441 * 12) // 5s blocks
	testing.SetRealm(testing.NewUserRealm(client))
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsContains(t, cur, "only the client", func() { Reclaim(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(client))
	Reclaim(cross(cur), id) // only the undelivered milestone comes back
	uassert.Equal(t, c0+3_000_000, bal(client))
	_, ms := DealStatus(id)
	uassert.Equal(t, MsSubmitted, ms[0])
	uassert.Equal(t, MsRefunded, ms[1])
	uassert.AbortsContains(t, cur, "no pending milestones", func() { Reclaim(cross(cur), id) })

	// the submitted one is still the worker's once review lapses
	testing.SetRealm(testing.NewUserRealm(someone))
	ReleaseAfterReview(cross(cur), id, 0)
	uassert.Equal(t, w0+2_000_000, bal(worker))
	st, _ := DealStatus(id)
	uassert.Equal(t, DealCompleted, st)
	uassert.Equal(t, int64(0), Escrowed())
}

func TestReclaimUnacceptedDeal(cur realm, t *testing.T) {
	reset()
	c0 := bal(client)
	fund(5_000_000)
	testing.SetRealm(testing.NewUserRealm(client))
	id := OpenDeal(cross(cur), worker, arb(false), "Logo design", stdMs, 60, 1440)
	testing.SkipHeights(1441 * 12) // 5s blocks
	testing.SetRealm(testing.NewUserRealm(client))
	Reclaim(cross(cur), id)
	uassert.Equal(t, c0+5_000_000, bal(client))
	st, _ := DealStatus(id)
	uassert.Equal(t, DealCancelled, st)
}

func TestStepDown(cur realm, t *testing.T) {
	reset()
	c0, w0 := bal(client), bal(worker)
	fund(5_000_000)
	testing.SetRealm(testing.NewUserRealm(client))
	id := OpenDeal(cross(cur), worker, arb(false), "Logo design", stdMs, 60, 1440)
	testing.SetRealm(testing.NewUserRealm(worker))
	Accept(cross(cur), id)
	Submit(cross(cur), id, 0, "sketches")
	testing.SetRealm(testing.NewUserRealm(client))
	Approve(cross(cur), id, 0)
	testing.SetRealm(testing.NewUserRealm(client))
	uassert.AbortsContains(t, cur, "only the worker", func() { StepDown(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(worker))
	StepDown(cross(cur), id)
	uassert.Equal(t, w0+2_000_000, bal(worker))
	uassert.Equal(t, c0+3_000_000, bal(client))
	st, ms := DealStatus(id)
	uassert.Equal(t, DealCompleted, st)
	uassert.Equal(t, MsRefunded, ms[1])
	uassert.AbortsContains(t, cur, "deal is completed", func() { StepDown(cross(cur), id) })
}

func TestManyDealsAccounting(cur realm, t *testing.T) {
	reset()
	base := bal(pkgAddr)
	fund(5_000_000)
	testing.SetRealm(testing.NewUserRealm(client))
	a := OpenDeal(cross(cur), worker, arb(true), "Logo design", stdMs, 60, 1440)
	fund(700)
	testing.SetRealm(testing.NewUserRealm(client))
	b := OpenDeal(cross(cur), worker, "", "Copy edit", "Pass one:300,Pass two:400", 5, 10)
	uassert.Equal(t, 2, b)
	uassert.Equal(t, int64(5_000_700), Escrowed())
	testing.SetRealm(testing.NewUserRealm(worker))
	Accept(cross(cur), a)
	Accept(cross(cur), b)
	Submit(cross(cur), b, 0, "done")
	testing.SetRealm(testing.NewUserRealm(client))
	Approve(cross(cur), b, 0)
	escrowCovered(t, base)
	uassert.Equal(t, int64(5_000_400), Escrowed())
	e, p, r := Totals()
	uassert.Equal(t, int64(5_000_400), e)
	uassert.Equal(t, int64(300), p)
	uassert.Equal(t, int64(0), r)
	uassert.Equal(t, 2, DealCount())
	uassert.Equal(t, pkgAddr, EscrowAddress())
}

func TestRender(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No deals yet"))
	fund(1_500_000)
	testing.SetRealm(testing.NewUserRealm(client))
	id := OpenDeal(cross(cur), worker, arbiter, "Site | <b>copy</b>", "Draft:1000000,Final:500000", 1440, 20160)
	home := Render("")
	uassert.True(t, strings.Contains(home, "# Stagepay"))
	uassert.True(t, strings.Contains(home, "**In escrow:** 1.5 GNOT"))
	uassert.True(t, strings.Contains(home, "Site \\| &lt;b&gt;copy&lt;/b&gt;"), "title is escaped")
	uassert.True(t, strings.Contains(home, ":deal/1)"))

	deal := Render("deal/1")
	uassert.True(t, strings.Contains(deal, "# Deal #1"))
	uassert.True(t, strings.Contains(deal, "**Status:** open"))
	uassert.True(t, strings.Contains(deal, "Review window: 1 day(s)"))
	uassert.True(t, strings.Contains(deal, "`Accept(1)`"))
	uassert.True(t, strings.Contains(deal, "| 0 | Draft | 1 GNOT | pending |"))

	testing.SetRealm(testing.NewUserRealm(worker))
	Accept(cross(cur), id)
	Submit(cross(cur), id, 0, "draft link")
	deal = Render("deal/1")
	uassert.True(t, strings.Contains(deal, "review until"))
	uassert.True(t, strings.Contains(deal, "`Approve(1, 0)`"))
	uassert.True(t, strings.Contains(deal, "`Submit(1, 1, note)`"))

	user := Render("user/" + worker.String())
	uassert.True(t, strings.Contains(user, "| worker |"))
	uassert.True(t, strings.Contains(Render("user/"+arbiter.String()), "| arbiter |"))
	uassert.True(t, strings.Contains(Render("user/"+someone.String()), "No deals yet"))
	uassert.True(t, strings.Contains(Render("user/bad"), "not a valid address"))
	uassert.True(t, strings.Contains(Render("deal/7"), "no deal 7"))
	uassert.True(t, strings.Contains(Render("deal/x"), "Not found"))
	uassert.True(t, strings.Contains(Render("other"), "Not found"))
}

func TestFormatting(t *testing.T) {
	uassert.Equal(t, "0 GNOT", fmtGNOT(0))
	uassert.Equal(t, "1 GNOT", fmtGNOT(1_000_000))
	uassert.Equal(t, "0.000001 GNOT", fmtGNOT(1))
	uassert.Equal(t, "2.5 GNOT", fmtGNOT(2_500_000))
	uassert.Equal(t, "1 hour(s)", fmtDur(60*60))
	uassert.Equal(t, "5 minute(s)", fmtDur(5*60))
	uassert.Equal(t, "2 day(s)", fmtDur(2*24*60*60))
	uassert.Equal(t, "2009-02-13 23:31 UTC", fmtTime(1234567890))
	long := strings.Repeat("a", 400)
	uassert.Equal(t, maxNoteLen, len(cleanNote(long)))
	uassert.Equal(t, "a b", cleanNote(" a\nb "))
	uassert.Equal(t, "0000000042", dealKey(42))
	uassert.True(t, dealKey(9) < dealKey(10), "keys sort by id")
}
