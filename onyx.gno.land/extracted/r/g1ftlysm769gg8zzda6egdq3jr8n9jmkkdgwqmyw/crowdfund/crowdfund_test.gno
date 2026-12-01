package crowdfund

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
)

// Must equal the module path in gnomod.toml. The deploy script rewrites both.
const testPkgPath = "gno.land/r/g1ftlysm769gg8zzda6egdq3jr8n9jmkkdgwqmyw/crowdfund"

// Addresses taken from the official Gno docs and examples.
var (
	owner    = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	alice    = address("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec")
	bob      = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	carol    = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	stranger = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
)

func reset() {
	campaigns = nil
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func TestCreateAndRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))

	id := CreateCampaign(cross(cur), "Community garden", "Seeds and tools.", 2500000, 3600)
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, CampaignCount())

	list := Render("")
	uassert.True(t, strings.Contains(list, "Community garden"), "list shows the title")
	uassert.True(t, strings.Contains(list, "0 of 2.5 GNOT"), "list shows progress in GNOT")

	detail := Render("1")
	uassert.True(t, strings.Contains(detail, "**Status:** active"), "detail shows status")
	uassert.True(t, strings.Contains(detail, "Seeds and tools."), "detail shows description")

	uassert.True(t, strings.Contains(Render("99"), "not found"), "unknown id renders a message")

	j := CampaignJSON(1)
	uassert.True(t, strings.Contains(j, `"title":"Community garden"`), "json title")
	uassert.True(t, strings.Contains(j, `"goal":2500000`), "json goal")
	uassert.True(t, strings.Contains(j, `"status":"active"`), "json status")
}

func TestCreateValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))

	uassert.AbortsWithMessage(t, cur, errTitle, func() { CreateCampaign(cross(cur), "  ", "d", 10, 120) })
	uassert.AbortsWithMessage(t, cur, errTitle, func() { CreateCampaign(cross(cur), "bad\ntitle", "d", 10, 120) })
	uassert.AbortsWithMessage(t, cur, errTitle, func() {
		CreateCampaign(cross(cur), strings.Repeat("x", 81), "d", 10, 120)
	})
	uassert.AbortsWithMessage(t, cur, errDescription, func() {
		CreateCampaign(cross(cur), "ok", strings.Repeat("x", 501), 10, 120)
	})
	uassert.AbortsWithMessage(t, cur, errGoal, func() { CreateCampaign(cross(cur), "ok", "d", 0, 120) })
	uassert.AbortsWithMessage(t, cur, errDuration, func() { CreateCampaign(cross(cur), "ok", "d", 10, 59) })
	uassert.AbortsWithMessage(t, cur, errDuration, func() {
		CreateCampaign(cross(cur), "ok", "d", 10, maxDurationSecs+1)
	})
	uassert.Equal(t, 0, CampaignCount())
}

func TestSuccessfulCampaignWithdraw(cur realm, t *testing.T) {
	reset()
	pkg := chain.PackageAddress(testPkgPath)

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateCampaign(cross(cur), "Goal reached", "", 1000, 120)

	// alice contributes 600
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(pkg, chain.Coins{{Denom: "ugnot", Amount: 600}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 600}})
	Contribute(cross(cur), id)

	// bob contributes 500
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.IssueCoins(pkg, chain.Coins{{Denom: "ugnot", Amount: 500}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500}})
	Contribute(cross(cur), id)

	// alice tops up, still one contributor entry
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(pkg, chain.Coins{{Denom: "ugnot", Amount: 100}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	Contribute(cross(cur), id)

	c := campaigns[0]
	uassert.Equal(t, int64(1200), c.raised)
	uassert.Equal(t, 2, c.contributors)
	uassert.Equal(t, "active", c.status(time.Now().Unix()))

	// Before the deadline nothing can be withdrawn or refunded.
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, errStillActive, func() { Withdraw(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, errStillActive, func() { Refund(cross(cur), id) })

	testing.SkipHeights(30) // 30 blocks x 5s = 150s, past the 120s deadline

	uassert.True(t, strings.Contains(Render("1"), "**Status:** succeeded"), "succeeded after deadline")

	// A non-owner cannot withdraw.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, errNotOwner, func() { Withdraw(cross(cur), id) })

	// Contributions are closed.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 50}})
	uassert.AbortsWithMessage(t, cur, errClosed, func() { Contribute(cross(cur), id) })

	// Refunds are closed because the goal was reached.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, errGoalMet, func() { Refund(cross(cur), id) })

	// The owner withdraws exactly what was raised, once.
	before := balance(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	Withdraw(cross(cur), id)
	uassert.Equal(t, int64(1200), balance(owner)-before)
	uassert.True(t, c.withdrawn, "marked withdrawn")
	uassert.AbortsWithMessage(t, cur, errAlreadyWithdrawn, func() { Withdraw(cross(cur), id) })
}

func TestFailedCampaignRefund(cur realm, t *testing.T) {
	reset()
	pkg := chain.PackageAddress(testPkgPath)

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateCampaign(cross(cur), "Goal missed", "", 1000, 120)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(pkg, chain.Coins{{Denom: "ugnot", Amount: 300}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 300}})
	Contribute(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.IssueCoins(pkg, chain.Coins{{Denom: "ugnot", Amount: 200}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 200}})
	Contribute(cross(cur), id)

	testing.SkipHeights(30)

	uassert.True(t, strings.Contains(Render("1"), "**Status:** failed"), "failed after deadline")

	// The owner cannot withdraw a failed campaign.
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, errGoalNotMet, func() { Withdraw(cross(cur), id) })

	// alice gets her 300 back, exactly once.
	before := balance(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	Refund(cross(cur), id)
	uassert.Equal(t, int64(300), balance(alice)-before)
	uassert.AbortsWithMessage(t, cur, errNothingToRefund, func() { Refund(cross(cur), id) })

	// A caller who never contributed gets nothing.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, errNothingToRefund, func() { Refund(cross(cur), id) })

	// bob's contribution is still refundable.
	before = balance(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	Refund(cross(cur), id)
	uassert.Equal(t, int64(200), balance(bob)-before)
}

func TestContributeGuards(cur realm, t *testing.T) {
	reset()

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateCampaign(cross(cur), "Guards", "", 1000, 120)

	// No coins attached.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errPayment, func() { Contribute(cross(cur), id) })

	// Wrong denomination.
	testing.SetOriginSend(chain.Coins{{Denom: "other", Amount: 10}})
	uassert.AbortsWithMessage(t, cur, errPayment, func() { Contribute(cross(cur), id) })

	// More than one denomination.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10}, {Denom: "other", Amount: 10}})
	uassert.AbortsWithMessage(t, cur, errPayment, func() { Contribute(cross(cur), id) })

	// Unknown campaign.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10}})
	uassert.AbortsWithMessage(t, cur, errUnknown, func() { Contribute(cross(cur), 42) })

	// An intermediate code realm (not a plain user) is rejected.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/wrapper"))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10}})
	uassert.AbortsWithMessage(t, cur, errNotUserCall, func() { Contribute(cross(cur), id) })

	uassert.Equal(t, int64(0), campaigns[0].raised)
}

func TestFormatGnot(t *testing.T) {
	uassert.Equal(t, "0", formatGnot(0))
	uassert.Equal(t, "1", formatGnot(1000000))
	uassert.Equal(t, "2.5", formatGnot(2500000))
	uassert.Equal(t, "0.000001", formatGnot(1))
	uassert.Equal(t, "12.34", formatGnot(12340000))
}

func TestJSONEscaping(t *testing.T) {
	uassert.Equal(t, `"a\"b"`, jsonString(`a"b`))
	uassert.Equal(t, `"a\\b"`, jsonString(`a\b`))
	uassert.Equal(t, `"l1\nl2"`, jsonString("l1\nl2"))
	uassert.Equal(t, "\"café\"", jsonString("café"))
	uassert.True(t, cleanText("plain", false), "plain text is clean")
	uassert.False(t, cleanText("a\x00b", true), "control byte rejected")
	uassert.False(t, cleanText("a\nb", false), "newline rejected when not allowed")
	uassert.True(t, cleanText("a\nb", true), "newline allowed when permitted")
}
