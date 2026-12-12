package hungryminds

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1zk3x6hfrdcscf2nzkgymjvcqna0vq5k4m48tj2/receipt/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	pkgAddr = chain.PackageAddress("gno.land/r/g1zk3x6hfrdcscf2nzkgymjvcqna0vq5k4m48tj2/hungryminds/v7")
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	carol   = testutils.TestAddress("carol")
	worker  = testutils.TestAddress("worker")
	boss    = testutils.TestAddress("boss")
)

const blocksPerDay = 86_400 / 5

func reset() {
	minds = avl.Tree{}
	jobs = avl.Tree{}
	pay = avl.Tree{}
	openBy = avl.Tree{}
	jobIndex = avl.Tree{}
	jobIDs = seqid.ID(0)
	treasury = 0
	admin = boss
	responder = ""
	modelKey = nil
	ghostAfter = MaxGhostAfter
	thoughtCost = DefaultThoughtCost
	deliveryFee = DefaultDeliveryFee
}

func coins(n int64) chain.Coins {
	if n == 0 {
		return nil
	}
	return chain.Coins{{"ugnot", n}}
}

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

func setup(cur realm, t *testing.T) int64 {
	reset()
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000_000}})
	testing.SetRealm(testing.NewUserRealm(boss))
	testing.SetOriginSend(nil)
	SetResponder(cross(cur), worker)
	SetModelKey(cross(cur), testKey)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(HatchPrice))
	id := Hatch(cross(cur), "Nova", 0, 3, 3, 2)
	testing.SetOriginSend(nil)
	Publish(cross(cur), id, "Explain a realm", 10_000)
	return id
}

func order(cur realm, id int64, prompt string) int64 {
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(10_000 + DefaultDeliveryFee))
	return OrderJob(cross(cur), id, 0, prompt)
}

func offsets(jid int64, resp, signed string) (int, int) {
	return strings.Index(signed, "sha256:"+GetJob(jid).ReqHash), strings.Index(signed, "sha256:"+receipt.HashHex(resp))
}

func deliver(cur realm, jid int64, resp, signed, sig string) {
	ra, sa := offsets(jid, resp, signed)
	Deliver(cross(cur), jid, resp, signed, sig, ra, sa)
}

func TestHatchMintsAnNFTWithFoodAndLook(cur realm, t *testing.T) {
	id := setup(cur, t)
	m := GetMind(id)
	uassert.Equal(t, alice, OwnerOf(id))
	uassert.Equal(t, HatchFood, m.Food)
	uassert.Equal(t, 3, m.Look.Eyes)
	uassert.Equal(t, HatchPrice-HatchFood-HatchReserve, Treasury())
	uassert.Equal(t, "full", Mood(id))
}

func TestHatchRejectsBadInput(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(HatchPrice - 1))
	uassert.AbortsContains(t, cur, "send exactly", func() { Hatch(cross(cur), "Nova", 0, 0, 0, 0) })
	testing.SetOriginSend(coins(HatchPrice))
	uassert.AbortsContains(t, cur, "look out of range", func() { Hatch(cross(cur), "Nova", 12, 0, 0, 0) })
	uassert.AbortsContains(t, cur, "1 to 24", func() { Hatch(cross(cur), "  ", 0, 0, 0, 0) })
	uassert.AbortsContains(t, cur, "may not contain", func() { Hatch(cross(cur), "a|b", 0, 0, 0, 0) })
}

func TestPaymentFromACodeRealmIsRefused(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/wrapper"))
	testing.SetOriginSend(coins(HatchPrice))
	uassert.AbortsContains(t, cur, "directly from your wallet", func() { Hatch(cross(cur), "Nova", 0, 0, 0, 0) })
}

func TestIdleBurnTenThoughtsADayGoesToTreasury(cur realm, t *testing.T) {
	id := setup(cur, t)
	before := Treasury()
	testing.SkipHeights(blocksPerDay)
	uassert.Equal(t, HatchFood-10*ThoughtCost(), FoodNow(id))
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(1_000))
	Feed(cross(cur), id, 1_000)
	uassert.Equal(t, HatchFood-10*ThoughtCost()+950, GetMind(id).Food)
	uassert.Equal(t, before+10*ThoughtCost()+50, Treasury())
}

func TestNeglectPutsItToSleepAndFeedingWakesIt(cur realm, t *testing.T) {
	id := setup(cur, t)
	testing.SkipHeights(blocksPerDay * 6)
	uassert.Equal(t, "asleep", Mood(id))
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(10_000 + DefaultDeliveryFee))
	uassert.AbortsContains(t, cur, "asleep", func() { OrderJob(cross(cur), id, 0, "hi") })
	testing.SetOriginSend(coins(47_500))
	Feed(cross(cur), id, 47_500)
	m := GetMind(id)
	uassert.Equal(t, int64(0), m.AsleepSince)
	uassert.Equal(t, "full", Mood(id))
}

func TestReviveWakesASleeper(cur realm, t *testing.T) {
	id := setup(cur, t)
	testing.SkipHeights(blocksPerDay * 6)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(coins(RevivePrice))
	Revive(cross(cur), id)
	uassert.Equal(t, int64(80_000), GetMind(id).Food)
	uassert.AbortsContains(t, cur, "awake", func() { Revive(cross(cur), id) })
}

func TestSleeperBecomesAGhostAfterTheWindow(cur realm, t *testing.T) {
	id := setup(cur, t)
	testing.SetRealm(testing.NewUserRealm(boss))
	testing.SetOriginSend(nil)
	SetGhostAfter(cross(cur), 3600)
	testing.SkipHeights(blocksPerDay * 5)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "not ready", func() { Reap(cross(cur), id) })
	testing.SkipHeights(3600/5 + 10)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(nil)
	Reap(cross(cur), id)
	m := GetMind(id)
	uassert.True(t, m.Ghost)
	uassert.Equal(t, "ghost", Mood(id))
	uassert.Equal(t, HatchReserve, m.Unclaimed)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "ghost cannot be listed", func() { List(cross(cur), id, 1) })
	testing.SetOriginSend(coins(1_000))
	uassert.AbortsContains(t, cur, "does not eat", func() { Feed(cross(cur), id, 1_000) })
	testing.SetOriginSend(nil)
	before := balance(alice)
	ClaimEarnings(cross(cur), id)
	uassert.Equal(t, before+HatchReserve, balance(alice))
}

func TestOnlyAdminConfigures(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "admin only", func() { SetResponder(cross(cur), alice) })
	uassert.AbortsContains(t, cur, "admin only", func() { SetModelKey(cross(cur), testKey) })
	uassert.AbortsContains(t, cur, "admin only", func() { SetGhostAfter(cross(cur), 3600) })
	testing.SetRealm(testing.NewUserRealm(boss))
	uassert.AbortsContains(t, cur, "between", func() { SetGhostAfter(cross(cur), 10) })
}

func TestServicesBelongToTheOwner(cur realm, t *testing.T) {
	id := setup(cur, t)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only the owner", func() { Publish(cross(cur), id, "x", 10_000) })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "price too low", func() { Publish(cross(cur), id, "x", 1) })
	SetService(cross(cur), id, 0, 10_000, false)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(10_000 + DefaultDeliveryFee))
	uassert.AbortsContains(t, cur, "not on offer", func() { OrderJob(cross(cur), id, 0, "hi") })
}

func TestJobIsPaidOnlyWithAValidModelSignature(cur realm, t *testing.T) {
	id := setup(cur, t)
	jid := order(cur, id, "who are you?")
	uassert.Equal(t, "open", GetJob(jid).Status)
	uassert.Equal(t, int64(1), GetMind(id).Open)

	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "approved responder", func() { deliver(cur, jid, testResponse, testSigned, testSig) })

	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsContains(t, cur, "signature does not match", func() { deliver(cur, jid, testResponse, testSigned, "00"+testSig[2:]) })

	before := Treasury()
	deliver(cur, jid, testResponse, testSigned, testSig)
	j := GetJob(jid)
	m := GetMind(id)
	uassert.Equal(t, "delivered", j.Status)
	uassert.Equal(t, receipt.HashHex(testResponse), j.RespHash)
	uassert.True(t, j.DeliveredAt > 0)
	uassert.True(t, IsResponse(jid, testResponse))
	uassert.False(t, IsResponse(jid, testResponse+" "))
	uassert.Equal(t, alice, j.Owner)
	uassert.Equal(t, HatchFood-ThoughtCost(), m.Food)
	uassert.Equal(t, int64(9_000), m.Unclaimed)
	uassert.Equal(t, before+1_000, Treasury())
	uassert.Equal(t, ThoughtCost()+DefaultDeliveryFee, Owed(worker))
	uassert.Equal(t, int64(0), m.Open)
	uassert.AbortsContains(t, cur, "not open", func() { deliver(cur, jid, testResponse, testSigned, testSig) })
}

func TestSignedHashesMustSitAtTheGivenOffsets(cur realm, t *testing.T) {
	id := setup(cur, t)
	jid := order(cur, id, "say two lines")
	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "does not name this response", func() { deliver(cur, jid, testResponse, testSigned2, testSig2) })
	ra, sa := offsets(jid, testResponse2, testSigned2)
	uassert.AbortsContains(t, cur, "does not name this request", func() { Deliver(cross(cur), jid, testResponse2, testSigned2, testSig2, ra+1, sa) })
	uassert.AbortsContains(t, cur, "does not name this response", func() { Deliver(cross(cur), jid, testResponse2, testSigned2, testSig2, ra, sa-1) })
	uassert.AbortsContains(t, cur, "does not name this response", func() { Deliver(cross(cur), jid, testResponse2, testSigned2, testSig2, ra, len(testSigned2)-10) })
	uassert.AbortsContains(t, cur, "does not name this request", func() { Deliver(cross(cur), jid, testResponse2, testSigned2, testSig2, -1, sa) })
	Deliver(cross(cur), jid, testResponse2, testSigned2, testSig2, ra, sa)
	uassert.True(t, IsResponse(jid, testResponse2))
}

func TestSignatureMustCoverThisJobsRequest(cur realm, t *testing.T) {
	id := setup(cur, t)
	jid := order(cur, id, "something else")
	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "does not name this request", func() { deliver(cur, jid, testResponse, testSigned, testSig) })
}

func TestDeliveryAfterDeadlineIsRefusedAndRefunded(cur realm, t *testing.T) {
	id := setup(cur, t)
	jid := order(cur, id, "who are you?")
	uassert.AbortsContains(t, cur, "deadline has not passed", func() { Refund(cross(cur), jid) })
	testing.SkipHeights(JobBlocks + 1)
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsContains(t, cur, "past its deadline", func() { deliver(cur, jid, testResponse, testSigned, testSig) })
	before := balance(bob)
	Refund(cross(cur), jid)
	uassert.Equal(t, before+10_000+DefaultDeliveryFee, balance(bob))
	uassert.Equal(t, int64(1), GetMind(id).Refunded)
	uassert.Equal(t, int64(0), GetMind(id).Open)
}

func TestOrderLimits(cur realm, t *testing.T) {
	id := setup(cur, t)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(10_000 + DefaultDeliveryFee))
	uassert.AbortsContains(t, cur, "your own gnome", func() { OrderJob(cross(cur), id, 0, "hi") })
	for i := 0; i < MaxOpenPerBuyer; i++ {
		order(cur, id, "hi")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(10_000 + DefaultDeliveryFee))
	uassert.AbortsContains(t, cur, "5 open jobs", func() { OrderJob(cross(cur), id, 0, "hi") })
	uassert.AbortsContains(t, cur, "1 to 1000", func() { OrderJob(cross(cur), id, 0, "") })
}

func TestBuyerRatesOnce(cur realm, t *testing.T) {
	id := setup(cur, t)
	jid := order(cur, id, "who are you?")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "only a delivered", func() { Rate(cross(cur), jid, 5) })
	testing.SetRealm(testing.NewUserRealm(worker))
	deliver(cur, jid, testResponse, testSigned, testSig)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "only the buyer", func() { Rate(cross(cur), jid, 5) })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "1 to 5", func() { Rate(cross(cur), jid, 6) })
	Rate(cross(cur), jid, 4)
	uassert.AbortsContains(t, cur, "already rated", func() { Rate(cross(cur), jid, 5) })
	uassert.Equal(t, "4.0", Rating(id))
}

func TestSaleMovesEverythingAndPaysTheSeller(cur realm, t *testing.T) {
	id := setup(cur, t)
	jid := order(cur, id, "who are you?")
	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	deliver(cur, jid, testResponse, testSigned, testSig)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only the owner", func() { List(cross(cur), id, 500_000) })
	testing.SetRealm(testing.NewUserRealm(alice))
	List(cross(cur), id, 500_000)

	sellerBefore := balance(alice)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(coins(500_000))
	Buy(cross(cur), id)

	m := GetMind(id)
	uassert.Equal(t, carol, OwnerOf(id))
	uassert.Equal(t, sellerBefore+500_000+9_000, balance(alice))
	uassert.Equal(t, HatchFood-ThoughtCost(), m.Food)
	uassert.Equal(t, int64(1), m.Delivered)
	uassert.Equal(t, 1, len(m.Services))
	uassert.Equal(t, int64(0), m.Unclaimed)
	uassert.Equal(t, int64(0), m.ForSale)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "only the owner", func() { ClaimEarnings(cross(cur), id) })
}

func TestOwnerClaimsEarningsButNeverTheFood(cur realm, t *testing.T) {
	id := setup(cur, t)
	jid := order(cur, id, "who are you?")
	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	deliver(cur, jid, testResponse, testSigned, testSig)
	wBefore := balance(worker)
	Withdraw(cross(cur))
	uassert.Equal(t, wBefore+ThoughtCost()+DefaultDeliveryFee, balance(worker))
	before := balance(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	ClaimEarnings(cross(cur), id)
	uassert.Equal(t, before+9_000, balance(alice))
	uassert.Equal(t, HatchFood-ThoughtCost(), GetMind(id).Food)
	uassert.AbortsContains(t, cur, "nothing to claim", func() { ClaimEarnings(cross(cur), id) })
}

func TestRenderShowsTheColonyAndAMind(cur realm, t *testing.T) {
	id := setup(cur, t)
	home := Render("")
	uassert.True(t, contains(home, "[Nova](:mind/"), home)
	page := Render("mind/" + strconv.FormatInt(id, 10))
	uassert.True(t, contains(page, "Explain a realm"), page)
	uassert.True(t, contains(Render("mind/999"), "Not found"))
}

func TestJSONStringEscapes(t *testing.T) {
	uassert.Equal(t, `"q\"b\\s\u000a"`, jsonString("q\"b\\s\n"))
	uassert.Equal(t, `"plain é <ok>"`, jsonString("plain é <ok>"))
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

func TestOpenJobsListsOnlyOpenOnes(cur realm, t *testing.T) {
	id := setup(cur, t)
	a := order(cur, id, "who are you?")
	b := order(cur, id, "say two lines")
	uassert.Equal(t, strconv.FormatInt(b, 10)+","+strconv.FormatInt(a, 10), OpenJobs(10))
	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	deliver(cur, a, testResponse, testSigned, testSig)
	uassert.Equal(t, strconv.FormatInt(b, 10), OpenJobs(10))
}

func TestPricesAreGovernableAndTheFeeIsFixedAtOrder(cur realm, t *testing.T) {
	id := setup(cur, t)
	jid := order(cur, id, "who are you?")
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "admin only", func() { SetDeliveryFee(cross(cur), 1) })
	uassert.AbortsContains(t, cur, "admin only", func() { SetThoughtCost(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(boss))
	uassert.AbortsContains(t, cur, "between 1 and", func() { SetThoughtCost(cross(cur), MaxThoughtCost+1) })
	uassert.AbortsContains(t, cur, "between 0 and", func() { SetDeliveryFee(cross(cur), -1) })
	SetDeliveryFee(cross(cur), 5_000)
	SetThoughtCost(cross(cur), 3_000)
	uassert.Equal(t, int64(5_000), DeliveryFee())
	testing.SetRealm(testing.NewUserRealm(worker))
	deliver(cur, jid, testResponse, testSigned, testSig)
	uassert.Equal(t, int64(3_000)+DefaultDeliveryFee, Owed(worker))
	uassert.Equal(t, HatchFood-3_000, GetMind(id).Food)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(10_000 + DefaultDeliveryFee))
	uassert.AbortsContains(t, cur, "send exactly 15000", func() { OrderJob(cross(cur), id, 0, "again") })
}

func TestJSONViewsDescribeTheColony(cur realm, t *testing.T) {
	id := setup(cur, t)
	a := order(cur, id, "first \"quoted\"")
	b := order(cur, id, "second")
	uassert.True(t, strings.HasPrefix(ColonyJSON(0, 10), `[{"id":`+strconv.FormatInt(id, 10)+`,"name":"Nova"`))
	m := MindJSON(id)
	uassert.True(t, contains(m, `"services":[{"id":0,"title":"Explain a realm","price":10000,"live":true}]`))
	uassert.True(t, contains(m, `"mood":"`))
	jobsOf := MindJobsJSON(id, 10)
	uassert.True(t, strings.Index(jobsOf, `"id":`+strconv.FormatInt(b, 10)) < strings.Index(jobsOf, `"id":`+strconv.FormatInt(a, 10)))
	uassert.True(t, contains(jobsOf, `"prompt":"first \"quoted\""`))
	uassert.True(t, contains(BuyerJobsJSON(bob, 1), `"id":`+strconv.FormatInt(b, 10)))
	uassert.Equal(t, "[]", BuyerJobsJSON(carol, 5))
	uassert.True(t, contains(EconomyJSON(), `"deliveryFee":40000`))
}
