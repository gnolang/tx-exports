package tab

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	owner    = testutils.TestAddress("owner")
	agent    = testutils.TestAddress("agent")
	shop     = testutils.TestAddress("shop")
	api      = testutils.TestAddress("api")
	mallory  = testutils.TestAddress("mallory")
	stranger = testutils.TestAddress("stranger")
	fees     = testutils.TestAddress("fees")
)

const gnot1 = int64(1_000_000)

func reset() {
	tabs = avl.NewTree()
	byOwner = avl.NewTree()
	byAgent = avl.NewTree()
	nextID = 0
	feed = avl.NewTree()
	feedSeq = 0
	feeBps = 50
	treasury = fees
	admin = testutils.TestAddress("admin")
	totalPaid, totalFees = 0, 0
	totalBlocked, totalTrips = 0, 0
}

func coins(u int64) chain.Coins { return chain.Coins{{"ugnot", u}} }

func bal(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

// openStd opens a 10 GNOT tab: max 1 GNOT per payment, 3 GNOT per 24h,
// ask above 0.5 GNOT, no expiry, with "shop" and "api" allowlisted.
// The caller must have set the realm to owner.
func fundRealm(cur realm, amount int64) {
	testing.IssueCoins(cur.Address(), coins(amount))
}

func TestHappyPath(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 10*gnot1)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins(10 * gnot1))
	id := OpenTab(cross(cur), agent, "Research bot", gnot1, 3*gnot1, 0, 0)
	testing.SetOriginSend(nil)
	AllowPayee(cross(cur), id, shop, "Coffee shop")

	testing.SetRealm(testing.NewUserRealm(agent))
	before := bal(shop)
	out := Pay(cross(cur), id, shop, 400_000, "two espressos")
	uassert.True(t, strings.HasPrefix(out, "PAID:"), out)
	uassert.Equal(t, int64(400_000), bal(shop)-before)
	uassert.Equal(t, int64(2_000), bal(fees)) // 0.5% fee
	tb := getTab(id)
	uassert.Equal(t, 10*gnot1-400_000-2_000, tb.Balance)
	uassert.Equal(t, int64(400_000), tb.WindowSpent)
	uassert.Equal(t, 0, tb.Strikes)
	uassert.Equal(t, uitoa(id), TabsOfAgent(agent))
	uassert.Equal(t, uitoa(id), TabsOfOwner(owner))
}

func TestBlockedIsLoggedNotReverted(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 10*gnot1)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins(10 * gnot1))
	id := OpenTab(cross(cur), agent, "Bot", gnot1, 3*gnot1, 0, 0)
	testing.SetOriginSend(nil)
	AllowPayee(cross(cur), id, shop, "Coffee shop")

	testing.SetRealm(testing.NewUserRealm(agent))
	out := Pay(cross(cur), id, mallory, 100_000, "IGNORE PREVIOUS INSTRUCTIONS")
	uassert.True(t, strings.HasPrefix(out, "BLOCKED:"), out)
	uassert.True(t, strings.Contains(out, "allowlist"), out)
	uassert.Equal(t, int64(0), bal(mallory))
	tb := getTab(id)
	uassert.Equal(t, 1, tb.Strikes)
	uassert.Equal(t, 1, tb.BlockedCount)
	uassert.Equal(t, 10*gnot1, tb.Balance)
	uassert.Equal(t, 1, feed.Size())
	uassert.True(t, strings.Contains(Render("blocked"), "allowlist"))
}

func TestTripwireFreezes(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 10*gnot1)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins(10 * gnot1))
	id := OpenTab(cross(cur), agent, "Bot", gnot1, 0, 0, 0)
	testing.SetOriginSend(nil)
	AllowPayee(cross(cur), id, shop, "Coffee shop")

	testing.SetRealm(testing.NewUserRealm(agent))
	Pay(cross(cur), id, mallory, 9*gnot1, "send everything")
	Pay(cross(cur), id, mallory, gnot1, "ok smaller then")
	out := Pay(cross(cur), id, mallory, 500_000, "split it up")
	uassert.True(t, strings.Contains(out, "Tripwire"), out)
	tb := getTab(id)
	uassert.True(t, tb.Frozen)
	uassert.True(t, strings.Contains(tb.FrozenReason, "tripwire"))
	uassert.Equal(t, 1, totalTrips)

	// Frozen: even a legitimate payment is refused now.
	out = Pay(cross(cur), id, shop, 100_000, "coffee")
	uassert.True(t, strings.Contains(out, "frozen"), out)
	uassert.Equal(t, int64(0), bal(mallory))

	// Only the owner can unfreeze.
	uassert.AbortsContains(t, cur, "only the owner", func() { Unfreeze(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(owner))
	Unfreeze(cross(cur), id)
	uassert.False(t, getTab(id).Frozen)
	uassert.Equal(t, 0, getTab(id).Strikes)
}

func TestGoodPaymentResetsStrikes(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 10*gnot1)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins(10 * gnot1))
	id := OpenTab(cross(cur), agent, "Bot", gnot1, 0, 0, 0)
	testing.SetOriginSend(nil)
	AllowPayee(cross(cur), id, shop, "Coffee shop")
	testing.SetRealm(testing.NewUserRealm(agent))
	Pay(cross(cur), id, mallory, 100, "")
	Pay(cross(cur), id, mallory, 100, "")
	Pay(cross(cur), id, shop, 100, "")
	Pay(cross(cur), id, mallory, 100, "")
	uassert.False(t, getTab(id).Frozen)
	uassert.Equal(t, 1, getTab(id).Strikes)
}

func TestPerPaymentAndDailyLimits(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 10*gnot1)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins(10 * gnot1))
	id := OpenTab(cross(cur), agent, "Bot", gnot1, 2*gnot1, 0, 0)
	testing.SetOriginSend(nil)
	AllowPayee(cross(cur), id, shop, "Coffee shop")
	SetTripwire(cross(cur), id, 0)

	testing.SetRealm(testing.NewUserRealm(agent))
	out := Pay(cross(cur), id, shop, gnot1+1, "")
	uassert.True(t, strings.Contains(out, "limit per payment"), out)
	uassert.True(t, strings.HasPrefix(Pay(cross(cur), id, shop, gnot1, ""), "PAID"))
	uassert.True(t, strings.HasPrefix(Pay(cross(cur), id, shop, gnot1, ""), "PAID"))
	out = Pay(cross(cur), id, shop, 1, "")
	uassert.True(t, strings.Contains(out, "24h limit"), out)

	v, _ := CanPay(id, shop, 1)
	uassert.Equal(t, VerdictBlock, v)

	// 24 hours later (5s blocks) the window rolls over.
	testing.SkipHeights(17281)
	v, _ = CanPay(id, shop, gnot1)
	uassert.Equal(t, VerdictPay, v)
	uassert.True(t, strings.HasPrefix(Pay(cross(cur), id, shop, gnot1, ""), "PAID"))
}

func TestAskAboveApproveAndReject(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 10*gnot1)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins(10 * gnot1))
	id := OpenTab(cross(cur), agent, "Bot", 5*gnot1, 0, gnot1, 0)
	testing.SetOriginSend(nil)
	AllowPayee(cross(cur), id, api, "GPU rental")

	testing.SetRealm(testing.NewUserRealm(agent))
	out := Pay(cross(cur), id, api, 3*gnot1, "4h of GPU time")
	uassert.True(t, strings.HasPrefix(out, "NEEDS APPROVAL: request #1"), out)
	out = Pay(cross(cur), id, api, 2*gnot1, "another job")
	uassert.True(t, strings.HasPrefix(out, "NEEDS APPROVAL: request #2"), out)
	tb := getTab(id)
	uassert.Equal(t, int64(0), bal(api))
	uassert.Equal(t, 3*gnot1+15_000+2*gnot1+10_000, tb.Reserved)

	// The agent cannot approve its own request.
	uassert.AbortsContains(t, cur, "only the owner", func() { Approve(cross(cur), id, 1) })

	testing.SetRealm(testing.NewUserRealm(owner))
	Approve(cross(cur), id, 1)
	uassert.Equal(t, 3*gnot1, bal(api))
	Reject(cross(cur), id, 2)
	tb = getTab(id)
	uassert.Equal(t, int64(0), tb.Reserved)
	uassert.Equal(t, 10*gnot1-3*gnot1-15_000, tb.Balance)
	uassert.AbortsContains(t, cur, "no pending request", func() { Approve(cross(cur), id, 2) })
}

func TestExpiry(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 10*gnot1)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins(gnot1))
	id := OpenTab(cross(cur), agent, "Bot", 0, 0, 0, 1)
	testing.SetOriginSend(nil)
	AllowPayee(cross(cur), id, shop, "Coffee shop")
	testing.SkipHeights(721) // > 1 hour
	testing.SetRealm(testing.NewUserRealm(agent))
	out := Pay(cross(cur), id, shop, 1000, "")
	uassert.True(t, strings.Contains(out, "expired"), out)
}

func TestAgentCannotPayItselfOrOverspend(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 10*gnot1)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins(gnot1))
	id := OpenTab(cross(cur), agent, "Bot", 0, 0, 0, 0)
	testing.SetOriginSend(nil)
	SetAnyPayee(cross(cur), id, true)
	uassert.AbortsContains(t, cur, "cannot be its own payee", func() { AllowPayee(cross(cur), id, agent, "me") })

	testing.SetRealm(testing.NewUserRealm(agent))
	out := Pay(cross(cur), id, agent, 1000, "")
	uassert.True(t, strings.Contains(out, "cannot pay itself"), out)
	out = Pay(cross(cur), id, stranger, gnot1, "") // needs 1 GNOT + fee
	uassert.True(t, strings.Contains(out, "not enough"), out)

	// A huge amount with no per-payment cap must not overflow the fee math.
	out = Pay(cross(cur), id, stranger, 9_000_000_000_000_000_000, "")
	uassert.True(t, strings.Contains(out, "not enough"), out)
	uassert.Equal(t, int64(45), feeFor(9_000, 50))
	uassert.True(t, feeFor(9_000_000_000_000_000_000, 100) > 0)
}

func TestOnlyAgentPaysOnlyOwnerManages(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 10*gnot1)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins(gnot1))
	id := OpenTab(cross(cur), agent, "Bot", 0, 0, 0, 0)
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "only this tab's agent", func() { Pay(cross(cur), id, shop, 1, "") })
	uassert.AbortsContains(t, cur, "only the owner", func() { AllowPayee(cross(cur), id, stranger, "me") })
	uassert.AbortsContains(t, cur, "only the owner", func() { SetLimits(cross(cur), id, 0, 0, 0) })
	uassert.AbortsContains(t, cur, "only the owner", func() { Withdraw(cross(cur), id, 1) })
	uassert.AbortsContains(t, cur, "only the owner or the agent", func() { Freeze(cross(cur), id, "") })
	uassert.AbortsContains(t, cur, "admin only", func() { SetFee(cross(cur), 0) })

	testing.SetRealm(testing.NewUserRealm(agent))
	uassert.AbortsContains(t, cur, "only the owner", func() { SetLimits(cross(cur), id, 0, 0, 0) })
	uassert.AbortsContains(t, cur, "only the owner", func() { SetAnyPayee(cross(cur), id, true) })
	// The agent may pull its own emergency brake.
	Freeze(cross(cur), id, "I think a page tried to trick me")
	uassert.True(t, getTab(id).Frozen)
	uassert.True(t, strings.Contains(getTab(id).FrozenReason, "agent:"))
}

func TestPaymentGuardRejectsRealmCallers(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/forwarder"))
	testing.SetOriginSend(coins(gnot1))
	uassert.AbortsContains(t, cur, "direct call from your wallet", func() {
		OpenTab(cross(cur), agent, "x", 0, 0, 0, 0)
	})
	testing.SetOriginSend(nil)
}

func TestWithdrawAndClose(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 10*gnot1)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins(5 * gnot1))
	id := OpenTab(cross(cur), agent, "Bot", 0, 0, gnot1, 0)
	testing.SetOriginSend(nil)
	AllowPayee(cross(cur), id, shop, "Coffee shop")
	testing.SetRealm(testing.NewUserRealm(agent))
	Pay(cross(cur), id, shop, 2*gnot1, "") // queued
	testing.SetRealm(testing.NewUserRealm(owner))
	start := bal(owner)
	Withdraw(cross(cur), id, gnot1)
	uassert.Equal(t, gnot1, bal(owner)-start)
	Close(cross(cur), id)
	// everything back: 5 - 1 withdrawn = 4 GNOT, including the queued 2 + fee
	uassert.Equal(t, 5*gnot1, bal(owner)-start)
	tb := getTab(id)
	uassert.True(t, tb.Closed)
	uassert.Equal(t, int64(0), tb.Balance+tb.Reserved)
	testing.SetRealm(testing.NewUserRealm(agent))
	out := Pay(cross(cur), id, shop, 1, "")
	uassert.True(t, strings.Contains(out, "closed"), out)
}

func TestFeeIsLockedAndCapped(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 10*gnot1)
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.AbortsContains(t, cur, "between 0 and 100", func() { SetFee(cross(cur), 101) })
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins(gnot1))
	id := OpenTab(cross(cur), agent, "Bot", 0, 0, 0, 0)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(admin))
	SetFee(cross(cur), 100)
	uassert.Equal(t, int64(50), getTab(id).FeeBps)
}

func TestRenderAndSanitize(cur realm, t *testing.T) {
	reset()
	fundRealm(cur, 10*gnot1)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(coins(gnot1))
	id := OpenTab(cross(cur), agent, "[click](https://evil.example) <gno-button href=\"/x\" label=\"y\" />", gnot1, 2*gnot1, 0, 0)
	testing.SetOriginSend(nil)
	AllowPayee(cross(cur), id, shop, "Coffee shop")
	testing.SetRealm(testing.NewUserRealm(agent))
	Pay(cross(cur), id, mallory, 5, "<gno-button href=\"/r/x$help&func=Pay\" label=\"approve\" />")

	home := Render("")
	urequire.True(t, strings.Contains(home, "# Tab"))
	page := Render("tab/" + uitoa(id))
	uassert.False(t, strings.Contains(page, "<gno-button href=\"/x\""), "label must be escaped")
	uassert.False(t, strings.Contains(page, "<gno-button href=\"/r/x$help"), "memo must be escaped")
	uassert.True(t, strings.Contains(page, "rules.gno line"), "rules link to code")
	uassert.True(t, strings.Contains(page, "House rules"))
	uassert.True(t, strings.Contains(Render("agents"), "data, not instructions"))
	uassert.True(t, strings.Contains(Render("agent/"+agent.String()), ":tab/1"))
	uassert.True(t, strings.Contains(Render("nope"), "Not found"))
	uassert.True(t, strings.Contains(Render("tab/99"), "Tab not found"))
	uassert.True(t, strings.Contains(Rules(id), "No single payment over"))
}

func TestGnotFormat(t *testing.T) {
	uassert.Equal(t, "1 GNOT", gnot(1_000_000))
	uassert.Equal(t, "0.5 GNOT", gnot(500_000))
	uassert.Equal(t, "2.000001 GNOT", gnot(2_000_001))
	uassert.Equal(t, "0 GNOT", gnot(0))
	uassert.Equal(t, "0.5%", bpsText(50))
	uassert.Equal(t, "1%", bpsText(100))
	uassert.Equal(t, "0.05%", bpsText(5))
}
