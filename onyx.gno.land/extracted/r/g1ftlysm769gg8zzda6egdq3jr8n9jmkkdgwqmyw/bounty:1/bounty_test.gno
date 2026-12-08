package bounty

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Must equal the module path in gnomod.toml. The deploy script rewrites both.
const testPkgPath = "gno.land/r/g1ftlysm769gg8zzda6egdq3jr8n9jmkkdgwqmyw/bounty"

// Addresses taken from the official Gno docs and examples.
var (
	poster   = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	alice    = address("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec")
	bob      = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	carol    = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	stranger = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
)

func reset() {
	bounties = nil
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func TestPostValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(poster))

	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errPayment, func() { Post(cross(cur), "Logo", "d", 3600) })

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	uassert.AbortsWithMessage(t, cur, errTitle, func() { Post(cross(cur), "  ", "d", 3600) })
	uassert.AbortsWithMessage(t, cur, errTitle, func() { Post(cross(cur), "bad\ntitle", "d", 3600) })
	uassert.AbortsWithMessage(t, cur, errDescription, func() {
		Post(cross(cur), "ok", strings.Repeat("x", 501), 3600)
	})
	uassert.AbortsWithMessage(t, cur, errDuration, func() { Post(cross(cur), "ok", "d", 59) })
	uassert.AbortsWithMessage(t, cur, errDuration, func() {
		Post(cross(cur), "ok", "d", maxDurationSecs+1)
	})
	uassert.Equal(t, 0, BountyCount())
}

func TestPostAndRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 2500000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2500000}})
	id := Post(cross(cur), "Design a logo", "A task.", 3600)
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, BountyCount())

	list := Render("")
	uassert.True(t, strings.Contains(list, "Design a logo"), "list shows the title")
	uassert.True(t, strings.Contains(list, "2.5 GNOT"), "list shows the reward in GNOT")

	detail := Render("1")
	uassert.True(t, strings.Contains(detail, "**Status:** open"), "detail shows status")
	uassert.True(t, strings.Contains(Render("99"), "not found"), "unknown id renders a message")

	j := BountyJSON(1)
	uassert.True(t, strings.Contains(j, `"reward":2500000`), "json reward")
	uassert.True(t, strings.Contains(j, `"status":"open"`), "json status")
}

func TestSubmitRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 1000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	id := Post(cross(cur), "Task", "A task.", 3600)

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, errPoster, func() { Submit(cross(cur), id, "mine") })

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, errSubmission, func() { Submit(cross(cur), id, "  ") })
	Submit(cross(cur), id, "Alice's work [x](http://evil)")
	uassert.AbortsWithMessage(t, cur, errAlreadySent, func() { Submit(cross(cur), id, "again") })

	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), id, "Bob's work")

	uassert.Equal(t, 2, len(bounties[0].subs))
	uassert.False(t, strings.Contains(Render("1"), "[x]("), "markdown links are escaped")
	uassert.True(t, strings.Contains(SubmissionsJSON(id), `"number":2`), "submissions json")
}

func TestAwardPaysTheWinnerOnce(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 1000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	id := Post(cross(cur), "Task", "A task.", 3600)

	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), id, "Alice's work")
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), id, "Bob's work")

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, errNotPoster, func() { Award(cross(cur), id, 1) })

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, errNoSubmission, func() { Award(cross(cur), id, 3) })
	uassert.AbortsWithMessage(t, cur, errStillOpen, func() { Refund(cross(cur), id) })

	before := balance(bob)
	Award(cross(cur), id, 2)
	uassert.Equal(t, int64(1000), balance(bob)-before)
	uassert.True(t, strings.Contains(Render("1"), "**Status:** awarded"), "awarded")
	uassert.True(t, strings.Contains(BountyJSON(id), `"winner":"`+bob.String()+`"`), "winner in json")

	uassert.AbortsWithMessage(t, cur, errSettled, func() { Award(cross(cur), id, 1) })
	uassert.AbortsWithMessage(t, cur, errSettled, func() { Refund(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, errClosed, func() { Submit(cross(cur), id, "late") })
}

func TestRefundWhenNobodySubmits(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 500}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500}})
	id := Post(cross(cur), "Nobody wants it", "A task.", 120)

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, errStillOpen, func() { Refund(cross(cur), id) })

	testing.SkipHeights(30) // 30 blocks x 5s = 150s, past the 120s deadline
	uassert.True(t, strings.Contains(Render("1"), "**Status:** expired"), "expired after deadline")

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, errClosed, func() { Submit(cross(cur), id, "too late") })

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, errNotPoster, func() { Refund(cross(cur), id) })

	before := balance(poster)
	testing.SetRealm(testing.NewUserRealm(poster))
	Refund(cross(cur), id)
	uassert.Equal(t, int64(500), balance(poster)-before)
	uassert.AbortsWithMessage(t, cur, errSettled, func() { Refund(cross(cur), id) })
}

func TestExpiredBountyWithSubmissionsMustBeAwarded(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 300}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 300}})
	id := Post(cross(cur), "Task", "A task.", 120)

	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), id, "entry")
	testing.SkipHeights(30)

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, errHasSubmission, func() { Refund(cross(cur), id) })

	before := balance(alice)
	Award(cross(cur), id, 1)
	uassert.Equal(t, int64(300), balance(alice)-before)
}

func TestUnknownBounty(cur realm, t *testing.T) {
	reset()
	uassert.AbortsWithMessage(t, cur, errUnknown, func() { Submit(cross(cur), 9, "x") })
	uassert.True(t, strings.Contains(Render(""), "No bounties yet"), "empty list")
}
