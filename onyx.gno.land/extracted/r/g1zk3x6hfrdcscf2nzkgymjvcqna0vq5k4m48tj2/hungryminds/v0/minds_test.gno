package hungryminds

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const testKey = "56cd49a7ad01035993d113fd8790fed316d37f7537e67d8a4d6c86ba423171ad"
const testResponse = "{\"id\":\"chat-1\",\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"I am Nova. I eat thoughts.\"}}]}"
const testSigned = "{\"event_log\":[{\"body_hash\":\"sha256:446570e8bddd6a45c95e0730808034cd8ee197812e52c132a3f9796501e51421\",\"type\":\"request.received\"},{\"body_hash\":\"sha256:5fc5427e306e8ee77308a4079758cae6f4fd9bba5a1bd0891b9cd5ae832c3a5a\",\"type\":\"response.returned\"}],\"key_id\":\"dstack-kms-receipt-ed25519-v1\"}"
const testSig = "7ccbfb209853cd3e685c24859b7a6207ee0b575e5e9a528b1103dc88a22942eb54442c53cd809e77da3de02635e841e8e9e55dd53d444cbf856faab480d1260b"

var (
	pkgAddr = chain.PackageAddress("gno.land/r/g1zk3x6hfrdcscf2nzkgymjvcqna0vq5k4m48tj2/hungryminds/v0")
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	carol   = testutils.TestAddress("carol")
	worker  = testutils.TestAddress("worker")
	boss    = testutils.TestAddress("boss")
)

func reset() {
	minds = avl.Tree{}
	jobs = avl.Tree{}
	pay = avl.Tree{}
	jobIDs = seqid.ID(0)
	treasury = 0
	admin = boss
	responder = ""
	modelKey = nil
}

func coins(n int64) chain.Coins {
	if n == 0 {
		return nil
	}
	return chain.Coins{{"ugnot", n}}
}

func balance(cur realm, a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

func setup(cur realm, t *testing.T) int64 {
	reset()
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 100_000_000}})
	testing.SetRealm(testing.NewUserRealm(boss))
	testing.SetOriginSend(coins(0))
	SetResponder(cross(cur), worker)
	SetModelKey(cross(cur), testKey)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(HatchPrice))
	return Hatch(cross(cur), "Nova")
}

func TestHatchMintsAnNFTWithFood(cur realm, t *testing.T) {
	id := setup(cur, t)
	uassert.Equal(t, alice, OwnerOf(id))
	uassert.Equal(t, HatchFood, GetMind(id).Food)
	uassert.Equal(t, HatchPrice-HatchFood, Treasury())
	uassert.Equal(t, "full", Mood(id))
}

func TestHatchNeedsExactPayment(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(HatchPrice-1))
	uassert.AbortsContains(t, cur, "send exactly", func() { Hatch(cross(cur), "Nova") })
}

func TestPaymentFromACodeRealmIsRefused(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/wrapper"))
	testing.SetOriginSend(chain.Coins{{"ugnot", HatchPrice}})
	uassert.AbortsContains(t, cur, "directly from your wallet", func() { Hatch(cross(cur), "Nova") })
}

func TestFeedSplitsNinetyFiveFive(cur realm, t *testing.T) {
	id := setup(cur, t)
	before := Treasury()
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(20_000))
	Feed(cross(cur), id, 20_000)
	uassert.Equal(t, HatchFood+19_000, GetMind(id).Food)
	uassert.Equal(t, before+1_000, Treasury())
}

func TestJobIsPaidOnlyWithAValidModelSignature(cur realm, t *testing.T) {
	id := setup(cur, t)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(10_000))
	jid := OrderJob(cross(cur), id, "who are you?")
	uassert.Equal(t, "open", GetJob(jid).Status)

	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(coins(0))
	uassert.AbortsContains(t, cur, "approved responder", func() {
		Deliver(cross(cur), jid, "I am Nova. I eat thoughts.", testResponse, testSigned, testSig)
	})

	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(coins(0))
	forged := "00" + testSig[2:]
	uassert.AbortsContains(t, cur, "signature does not match", func() {
		Deliver(cross(cur), jid, "I am Nova. I eat thoughts.", testResponse, testSigned, forged)
	})
	uassert.AbortsContains(t, cur, "not the content", func() {
		Deliver(cross(cur), jid, "I am someone else.", testResponse, testSigned, testSig)
	})

	treasuryBefore := Treasury()
	Deliver(cross(cur), jid, "I am Nova. I eat thoughts.", testResponse, testSigned, testSig)
	j := GetJob(jid)
	m := GetMind(id)
	uassert.Equal(t, "delivered", j.Status)
	uassert.Equal(t, "I am Nova. I eat thoughts.", j.Reply)
	uassert.Equal(t, HatchFood-ThoughtCost, m.Food)
	uassert.Equal(t, int64(9_000), m.Unclaimed)
	uassert.Equal(t, treasuryBefore+1_000, Treasury())
	uassert.Equal(t, ThoughtCost, Owed(worker))
	uassert.Equal(t, int64(1), m.Delivered)
}

func TestSignatureMustCoverThisJobsRequest(cur realm, t *testing.T) {
	id := setup(cur, t)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(10_000))
	jid := OrderJob(cross(cur), id, "something else")
	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(coins(0))
	uassert.AbortsContains(t, cur, "does not name this request", func() {
		Deliver(cross(cur), jid, "I am Nova. I eat thoughts.", testResponse, testSigned, testSig)
	})
}

func TestUnansweredJobIsRefundedAfterDeadline(cur realm, t *testing.T) {
	id := setup(cur, t)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(10_000))
	jid := OrderJob(cross(cur), id, "who are you?")
	uassert.AbortsContains(t, cur, "deadline has not passed", func() { Refund(cross(cur), jid) })
	testing.SkipHeights(JobBlocks + 1)
	before := balance(cur, bob)
	Refund(cross(cur), jid)
	uassert.Equal(t, before+10_000, balance(cur, bob))
	uassert.Equal(t, "refunded", GetJob(jid).Status)
	uassert.Equal(t, int64(1), GetMind(id).Refunded)
}

func TestAsleepMindTakesNoJobs(cur realm, t *testing.T) {
	id := setup(cur, t)
	mustMind(id).Food = ThoughtCost - 1
	uassert.Equal(t, "asleep", Mood(id))
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(10_000))
	uassert.AbortsContains(t, cur, "asleep", func() { OrderJob(cross(cur), id, "hi") })
}

func TestOwnerCannotOrderFromOwnMind(cur realm, t *testing.T) {
	id := setup(cur, t)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(10_000))
	uassert.AbortsContains(t, cur, "your own Mind", func() { OrderJob(cross(cur), id, "hi") })
}

func TestSaleMovesTheMindWithFoodAndRecordAndPaysTheSeller(cur realm, t *testing.T) {
	id := setup(cur, t)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(10_000))
	jid := OrderJob(cross(cur), id, "who are you?")
	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(coins(0))
	Deliver(cross(cur), jid, "I am Nova. I eat thoughts.", testResponse, testSigned, testSig)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(0))
	uassert.AbortsContains(t, cur, "only the owner lists", func() { List(cross(cur), id, 500_000) })
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	List(cross(cur), id, 500_000)

	sellerBefore := balance(cur, alice)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(coins(500_000))
	Buy(cross(cur), id)

	m := GetMind(id)
	uassert.Equal(t, carol, OwnerOf(id))
	uassert.Equal(t, sellerBefore+500_000+9_000, balance(cur, alice))
	uassert.Equal(t, HatchFood-ThoughtCost, m.Food)
	uassert.Equal(t, int64(1), m.Delivered)
	uassert.Equal(t, int64(0), m.Unclaimed)
	uassert.Equal(t, int64(0), m.ForSale)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	uassert.AbortsContains(t, cur, "only the owner claims", func() { ClaimEarnings(cross(cur), id) })
}

func TestOwnerClaimsEarningsButNeverTheFood(cur realm, t *testing.T) {
	id := setup(cur, t)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(10_000))
	jid := OrderJob(cross(cur), id, "who are you?")
	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(coins(0))
	Deliver(cross(cur), jid, "I am Nova. I eat thoughts.", testResponse, testSigned, testSig)
	before := balance(cur, alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	ClaimEarnings(cross(cur), id)
	uassert.Equal(t, before+9_000, balance(cur, alice))
	uassert.Equal(t, HatchFood-ThoughtCost, GetMind(id).Food)
	uassert.AbortsContains(t, cur, "nothing to claim", func() { ClaimEarnings(cross(cur), id) })
}

func TestResponderWithdrawsThoughtCosts(cur realm, t *testing.T) {
	id := setup(cur, t)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coins(10_000))
	jid := OrderJob(cross(cur), id, "who are you?")
	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(coins(0))
	Deliver(cross(cur), jid, "I am Nova. I eat thoughts.", testResponse, testSigned, testSig)
	before := balance(cur, worker)
	Withdraw(cross(cur))
	uassert.Equal(t, before+ThoughtCost, balance(cur, worker))
	uassert.Equal(t, int64(0), Owed(worker))
}

func TestOnlyAdminConfigures(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coins(0))
	uassert.AbortsContains(t, cur, "admin only", func() { SetResponder(cross(cur), alice) })
	uassert.AbortsContains(t, cur, "admin only", func() { SetModelKey(cross(cur), testKey) })
}

func TestJSONStringEscapes(t *testing.T) {
	uassert.Equal(t, `"q\"b\\s\u000a"`, jsonString("q\"b\\s\n"))
}
