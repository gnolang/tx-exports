package ontab

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	merchant = testutils.TestAddress("merchant")
	alice    = testutils.TestAddress("alice")
	bob      = testutils.TestAddress("bob")
)

const month = int64(30 * 24 * 3600)

// realmAddr is this realm's own address. In tests `cur` reports the faked
// caller after testing.SetRealm, so it can't be used for this.
var realmAddr = chain.PackageAddress("gno.land/r/nym-scottof001/ontab/v0")

func reset() {
	plans = avl.Tree{}
	byOwner = avl.Tree{}
	byUser = avl.Tree{}
	nextPlan = seqid.ID(0)
}

func ugnot(n int64) chain.Coins { return chain.Coins{chain.NewCoin("ugnot", n)} }

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoins(addr).AmountOf("ugnot")
}

// fund simulates a wallet call carrying `amount`: the chain moves the coins to
// the realm before the call, and OriginSend reports them.
func fund(_ realm, amount int64) {
	testing.IssueCoins(realmAddr, ugnot(amount))
	testing.SetOriginSend(ugnot(amount))
}

func TestCreatePlanValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(merchant))
	uassert.AbortsContains(t, cur, "name", func() { CreatePlan(cross(cur), "", 1, month) })
	uassert.AbortsContains(t, cur, "name", func() { CreatePlan(cross(cur), strings.Repeat("x", 65), 1, month) })
	uassert.AbortsContains(t, cur, "price", func() { CreatePlan(cross(cur), "A", 0, month) })
	uassert.AbortsContains(t, cur, "price", func() { CreatePlan(cross(cur), "A", MaxPrice+1, month) })
	uassert.AbortsContains(t, cur, "period", func() { CreatePlan(cross(cur), "A", 1, 59) })
	uassert.AbortsContains(t, cur, "period", func() { CreatePlan(cross(cur), "A", 1, MaxPeriodSeconds+1) })
	uassert.Equal(t, 0, PlanCount())
}

func TestCreatePlan(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(merchant))
	id := CreatePlan(cross(cur), "Supporter", 1_000_000, month)
	uassert.Equal(t, uint64(1), id)
	p := GetPlan(id)
	uassert.Equal(t, merchant.String(), p.Merchant)
	uassert.Equal(t, int64(1_000_000), p.Price)
	uassert.True(t, p.Active)
	uassert.Equal(t, 1, len(PlansOf(merchant)))
	uassert.Equal(t, 0, len(PlansOf(alice)))
}

func TestSubscribePaysMerchant(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(merchant))
	id := CreatePlan(cross(cur), "Supporter", 1_000_000, month)
	before := balance(merchant)

	testing.SetRealm(testing.NewUserRealm(alice))
	fund(cur, 3_000_000)
	Subscribe(cross(cur), id, 3)

	uassert.Equal(t, before+3_000_000, balance(merchant))
	uassert.Equal(t, int64(0), balance(realmAddr), "realm must not keep funds")
	uassert.True(t, IsActive(id, alice))
	uassert.False(t, IsActive(id, bob))
	uassert.Equal(t, time.Now().Unix()+3*month, ExpiresAt(id, alice))
	p := GetPlan(id)
	uassert.Equal(t, 1, p.Subscribers)
	uassert.Equal(t, int64(3_000_000), p.Revenue)
	subs := SubscriptionsOf(alice)
	uassert.Equal(t, 1, len(subs))
	uassert.Equal(t, "Supporter", subs[0].PlanName)
	uassert.True(t, subs[0].Active)
}

func TestSubscribeRequiresExactPayment(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(merchant))
	id := CreatePlan(cross(cur), "Supporter", 1_000_000, month)

	testing.SetRealm(testing.NewUserRealm(alice))
	fund(cur, 999_999)
	uassert.AbortsContains(t, cur, "send exactly 1000000ugnot", func() { Subscribe(cross(cur), id, 1) })
	fund(cur, 2_000_000)
	uassert.AbortsContains(t, cur, "send exactly", func() { Subscribe(cross(cur), id, 1) })
	testing.SetOriginSend(chain.Coins{chain.NewCoin("foo", 1_000_000)})
	uassert.AbortsContains(t, cur, "send exactly", func() { Subscribe(cross(cur), id, 1) })
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "send exactly", func() { Subscribe(cross(cur), id, 1) })
	uassert.AbortsContains(t, cur, "periods", func() { Subscribe(cross(cur), id, 0) })
	uassert.AbortsContains(t, cur, "periods", func() { Subscribe(cross(cur), id, MaxPeriodsPerPay+1) })
	uassert.AbortsContains(t, cur, "unknown plan", func() { Subscribe(cross(cur), 42, 1) })
	uassert.False(t, IsActive(id, alice))
}

func TestRenewEarlyExtendsFromExpiry(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(merchant))
	id := CreatePlan(cross(cur), "Hourly", 100, 3600)

	testing.SetRealm(testing.NewUserRealm(alice))
	fund(cur, 100)
	Subscribe(cross(cur), id, 1)
	first := ExpiresAt(id, alice)

	testing.SkipHeights(10) // 50 seconds later, still active
	fund(cur, 200)
	Subscribe(cross(cur), id, 2)
	uassert.Equal(t, first+2*3600, ExpiresAt(id, alice), "early renewal keeps paid time")
	uassert.Equal(t, int64(3), SubscriptionsOf(alice)[0].Periods)
}

func TestExpiryAndResubscribe(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(merchant))
	id := CreatePlan(cross(cur), "Minute", 10, 60)

	testing.SetRealm(testing.NewUserRealm(alice))
	fund(cur, 10)
	Subscribe(cross(cur), id, 1)
	uassert.True(t, IsActive(id, alice))

	testing.SkipHeights(13) // 65 seconds
	uassert.False(t, IsActive(id, alice))
	uassert.False(t, SubscriptionsOf(alice)[0].Active)

	fund(cur, 10)
	Subscribe(cross(cur), id, 1)
	uassert.Equal(t, time.Now().Unix()+60, ExpiresAt(id, alice), "expired subscriptions restart from now")
	uassert.Equal(t, 1, GetPlan(id).Subscribers, "same subscriber counted once")
}

func TestPausePlan(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(merchant))
	id := CreatePlan(cross(cur), "Supporter", 100, month)

	testing.SetRealm(testing.NewUserRealm(alice))
	fund(cur, 100)
	Subscribe(cross(cur), id, 1)
	uassert.AbortsContains(t, cur, "only the merchant", func() { SetPlanActive(cross(cur), id, false) })

	testing.SetRealm(testing.NewUserRealm(merchant))
	SetPlanActive(cross(cur), id, false)

	testing.SetRealm(testing.NewUserRealm(bob))
	fund(cur, 100)
	uassert.AbortsContains(t, cur, "paused", func() { Subscribe(cross(cur), id, 1) })
	uassert.True(t, IsActive(id, alice), "existing subscriptions keep running")

	testing.SetRealm(testing.NewUserRealm(merchant))
	SetPlanActive(cross(cur), id, true)
	testing.SetRealm(testing.NewUserRealm(bob))
	fund(cur, 100)
	Subscribe(cross(cur), id, 1)
	uassert.True(t, IsActive(id, bob))
}

func TestMerchantCannotSelfSubscribe(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(merchant))
	id := CreatePlan(cross(cur), "Supporter", 100, month)
	fund(cur, 100)
	uassert.AbortsContains(t, cur, "own plan", func() { Subscribe(cross(cur), id, 1) })
}

func TestSubscribeRejectsRealmCaller(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(merchant))
	id := CreatePlan(cross(cur), "Supporter", 100, month)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/proxy"))
	fund(cur, 100)
	uassert.AbortsContains(t, cur, "directly from a wallet", func() { Subscribe(cross(cur), id, 1) })
}

func TestUnknownPlanIsInactive(t *testing.T) {
	reset()
	uassert.False(t, IsActive(7, alice))
	uassert.Equal(t, int64(0), ExpiresAt(7, alice))
}

func TestListPlansNewestFirst(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(merchant))
	CreatePlan(cross(cur), "One", 1, month)
	CreatePlan(cross(cur), "Two", 1, month)
	CreatePlan(cross(cur), "Three", 1, month)
	list := ListPlans(0, 2)
	uassert.Equal(t, 2, len(list))
	uassert.Equal(t, "Three", list[0].Name)
	uassert.Equal(t, "Two", list[1].Name)
	uassert.Equal(t, "One", ListPlans(2, 10)[0].Name)
}

func TestRender(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No plans yet"))
	testing.SetRealm(testing.NewUserRealm(merchant))
	id := CreatePlan(cross(cur), "VIP <b>club</b>", 2_500_000, month)
	testing.SetRealm(testing.NewUserRealm(alice))
	fund(cur, 2_500_000)
	Subscribe(cross(cur), id, 1)

	home := Render("")
	uassert.True(t, strings.Contains(home, "2.5 GNOT / 30 days"), home)
	uassert.False(t, strings.Contains(home, "<b>"), "names must be sanitized")
	page := Render("plan/1")
	uassert.True(t, strings.Contains(page, "Active now | 1"), page)
	uassert.True(t, strings.Contains(page, alice.String()), page)
	uassert.True(t, strings.Contains(Render("user/"+alice.String()), "**active**"))
	uassert.True(t, strings.Contains(Render("plan/99"), "not found"))
	uassert.True(t, strings.Contains(Render("user/nope"), "Invalid address"))
}

func TestFormatting(t *testing.T) {
	uassert.Equal(t, "1 GNOT", gnot(1_000_000))
	uassert.Equal(t, "0.000001 GNOT", gnot(1))
	uassert.Equal(t, "30 days", duration(month))
	uassert.Equal(t, "1 hour", duration(3600))
	uassert.Equal(t, "90 minutes", duration(5400))
	uassert.Equal(t, "1 minute", duration(60))
	uassert.Equal(t, "45 seconds", duration(45))
}
