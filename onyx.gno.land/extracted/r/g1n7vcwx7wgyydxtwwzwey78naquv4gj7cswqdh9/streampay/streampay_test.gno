package streampay

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const testPkgPath = "gno.land/r/g1n7vcwx7wgyydxtwwzwey78naquv4gj7cswqdh9/streampay"

func resetState() {
	streamSeq = 0
	splitGroupSeq = 0
	streams = avl.NewTree()
	accounts = avl.NewTree()
	totalLocked = 0
	totalStreamed = 0
	totalFunded = 0
	totalCount = 0
}

func fundRealm(amt int64) {
	pkgAddr := chain.PackageAddress(testPkgPath)
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: DenomUGNOT, Amount: amt}})
}

func TestStreamLifecycleCliffTopUpAndConservation(cur realm, t *testing.T) {
	defer resetState()

	sender := testutils.TestAddress("sender")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	pkgAddr := chain.PackageAddress(testPkgPath)
	ro := banker.NewReadonlyBanker()

	fundRealm(1_500_000)

	// 1. Create a 1,000,000 ugnot stream over 1000s with a 250s cliff.
	testing.SetRealm(testing.NewUserRealm(sender))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1_000_000}})
	id := CreateStream(cross(cur), alice, "Core Protocol Payroll", 0, 250, 1000, true)

	uassert.Equal(t, 1, StreamCount())
	uassert.Equal(t, int64(1_000_000), TotalLocked())

	// 2. Before cliff: withdrawal must abort.
	testing.SkipHeights(1) // +5s
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "no vested balance available to withdraw", func() {
		Withdraw(cross(cur), id, 0)
	})

	// 3. Advance past cliff (500s => 50% vested = 500,000 ugnot).
	testing.SkipHeights(100) // ~500s
	s := mustGetStream(id)
	claimableNow := s.ClaimableAt(time.Now().Unix())
	uassert.True(t, claimableNow >= 500_000)

	// Unauthorized withdraw rejected.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "only the stream recipient can withdraw", func() {
		Withdraw(cross(cur), id, 100_000)
	})

	// Partial withdraw of 200,000 ugnot by Alice.
	aliceBefore := ro.GetCoin(alice, DenomUGNOT)
	testing.SetRealm(testing.NewUserRealm(alice))
	got := Withdraw(cross(cur), id, 200_000)
	uassert.Equal(t, int64(200_000), got)
	uassert.Equal(t, aliceBefore+200_000, ro.GetCoin(alice, DenomUGNOT))
	uassert.Equal(t, int64(800_000), TotalLocked())

	// 4. Top up stream with +500,000 ugnot (extends EndTime by 500s).
	oldEnd := s.EndTime
	testing.SetRealm(testing.NewUserRealm(sender))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 500_000}})
	newEnd := TopUpStream(cross(cur), id)
	uassert.Equal(t, oldEnd+500, newEnd)
	uassert.Equal(t, int64(1_500_000), s.TotalAmount)
	uassert.Equal(t, int64(1_300_000), TotalLocked())

	// 5. Alice transfers recipient rights to Bob.
	testing.SetRealm(testing.NewUserRealm(alice))
	TransferRecipient(cross(cur), id, bob)
	uassert.Equal(t, bob, s.Recipient)

	// 6. Fast-forward past newEnd; Bob withdraws entire remaining 1,300,000 ugnot.
	testing.SkipHeights(400)
	bobBefore := ro.GetCoin(bob, DenomUGNOT)
	testing.SetRealm(testing.NewUserRealm(bob))
	gotBob := Withdraw(cross(cur), id, 0)
	uassert.Equal(t, int64(1_300_000), gotBob)
	uassert.Equal(t, bobBefore+1_300_000, ro.GetCoin(bob, DenomUGNOT))
	uassert.Equal(t, string(StatusCompleted), string(s.Status))
	uassert.Equal(t, int64(0), TotalLocked())
	uassert.Equal(t, int64(1_500_000), TotalStreamed())
	uassert.Equal(t, int64(0), ro.GetCoin(pkgAddr, DenomUGNOT))
}

func TestSplitStreamsCancelAndBatchWithdraw(cur realm, t *testing.T) {
	defer resetState()

	dao := testutils.TestAddress("dao")
	dev1 := testutils.TestAddress("dev1")
	dev2 := testutils.TestAddress("dev2")
	pkgAddr := chain.PackageAddress(testPkgPath)
	ro := banker.NewReadonlyBanker()

	fundRealm(1_000_001)

	// 1. Atomic 2-way split (60% dev1, 40% dev2) with odd 1 ugnot remainder.
	testing.SetRealm(testing.NewUserRealm(dao))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1_000_001}})
	spec := dev1.String() + ":6000;" + dev2.String() + ":4000"
	idsCSV := CreateSplitStreams(cross(cur), "Q4 Core Grant", spec, 0, 0, 1000, true)
	ids := strings.Split(idsCSV, ",")
	uassert.Equal(t, 2, len(ids))
	uassert.Equal(t, int64(1_000_001), TotalLocked())

	s1 := mustGetStream(ids[0])
	s2 := mustGetStream(ids[1])
	uassert.Equal(t, int64(1_000_001), s1.TotalAmount+s2.TotalAmount)

	// 2. Advance ~500s and cancel stream 1: dev1 gets vested, dao gets unvested refund.
	testing.SkipHeights(100)
	daoBefore := ro.GetCoin(dao, DenomUGNOT)
	dev1Before := ro.GetCoin(dev1, DenomUGNOT)
	testing.SetRealm(testing.NewUserRealm(dao))
	CancelStream(cross(cur), ids[0])

	uassert.Equal(t, string(StatusCanceled), string(s1.Status))
	uassert.True(t, ro.GetCoin(dev1, DenomUGNOT) > dev1Before)
	uassert.True(t, ro.GetCoin(dao, DenomUGNOT) > daoBefore)
	// Exact conservation on canceled stream: paid + refunded == original total.
	uassert.Equal(t, s1.TotalAmount, (ro.GetCoin(dev1, DenomUGNOT)-dev1Before)+(ro.GetCoin(dao, DenomUGNOT)-daoBefore))

	// 3. Fast-forward past end; dev2 uses BatchWithdraw to collect 100% of stream 2.
	testing.SkipHeights(300)
	dev2Before := ro.GetCoin(dev2, DenomUGNOT)
	testing.SetRealm(testing.NewUserRealm(dev2))
	claimed := BatchWithdraw(cross(cur), ids[1])
	uassert.Equal(t, s2.TotalAmount, claimed)
	uassert.Equal(t, dev2Before+s2.TotalAmount, ro.GetCoin(dev2, DenomUGNOT))

	// Zero dust left in realm bank account!
	uassert.Equal(t, int64(0), TotalLocked())
	uassert.Equal(t, int64(0), ro.GetCoin(pkgAddr, DenomUGNOT))

	// 4. Verify all Render routes + JSON API.
	home := Render("")
	uassert.True(t, strings.Contains(home, "Q4 Core Grant"))
	uassert.True(t, strings.Contains(home, "data:image/svg+xml;base64,"))

	detail := Render("stream/" + ids[0])
	uassert.True(t, strings.Contains(detail, "CANCELED"))

	acct := Render("addr/" + dev2.String())
	uassert.True(t, strings.Contains(acct, "RECIPIENT"))

	api := Render("api/state")
	uassert.True(t, strings.Contains(api, `"streamCount":2`))
}

func TestNonCancelableStreamProtection(cur realm, t *testing.T) {
	defer resetState()

	sender := testutils.TestAddress("sender2")
	recip := testutils.TestAddress("recip2")
	fundRealm(500_000)

	testing.SetRealm(testing.NewUserRealm(sender))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 500_000}})
	id := CreateStream(cross(cur), recip, "Immutable Vesting", 0, 0, 1000, false)

	uassert.AbortsWithMessage(t, cur, "stream is non-cancelable", func() {
		CancelStream(cross(cur), id)
	})
}
