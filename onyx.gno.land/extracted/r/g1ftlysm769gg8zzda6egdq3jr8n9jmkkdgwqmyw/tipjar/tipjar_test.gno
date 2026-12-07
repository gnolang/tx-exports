package tipjar

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Must equal the module path in gnomod.toml. The deploy script rewrites both.
const testPkgPath = "gno.land/r/g1ftlysm769gg8zzda6egdq3jr8n9jmkkdgwqmyw/tipjar"

// Addresses taken from the official Gno docs and examples.
var (
	owner    = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	alice    = address("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec")
	bob      = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	stranger = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
)

func reset() {
	jars = nil
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func send(amount int64) {
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: amount}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func TestCreateAndRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateJar(cross(cur), "Coffee fund", "Buy me a coffee.")
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, JarCount())
	uassert.True(t, strings.Contains(Render(""), "Coffee fund"), "list shows the title")
	uassert.True(t, strings.Contains(Render("1"), "No tips yet."), "empty jar")
	uassert.True(t, strings.Contains(Render("9"), "not found"), "unknown id renders a message")
	uassert.True(t, strings.Contains(JarJSON(1), `"title":"Coffee fund"`), "json title")
}

func TestCreateValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, errTitle, func() { CreateJar(cross(cur), "  ", "d") })
	uassert.AbortsWithMessage(t, cur, errTitle, func() { CreateJar(cross(cur), "bad\ntitle", "d") })
	uassert.AbortsWithMessage(t, cur, errTitle, func() { CreateJar(cross(cur), strings.Repeat("x", 81), "d") })
	uassert.AbortsWithMessage(t, cur, errDescription, func() { CreateJar(cross(cur), "ok", strings.Repeat("x", 301)) })
	uassert.Equal(t, 0, JarCount())
}

func TestTipAndWithdraw(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateJar(cross(cur), "Jar", "")

	testing.SetRealm(testing.NewUserRealm(alice))
	send(600)
	Tip(cross(cur), id, "Alice", "Thanks!")
	testing.SetRealm(testing.NewUserRealm(bob))
	send(400)
	Tip(cross(cur), id, "", "")
	testing.SetRealm(testing.NewUserRealm(alice))
	send(100)
	Tip(cross(cur), id, "Alice", "Again")

	j := jars[0]
	uassert.Equal(t, int64(1100), j.total)
	uassert.Equal(t, 3, len(j.tips))
	uassert.Equal(t, 2, j.tipperCount)
	page := Render("1")
	uassert.True(t, strings.Contains(page, "**Anonymous** tipped"), "anonymous tips are labelled")
	uassert.True(t, strings.Contains(page, "**Alice** tipped 0.0006 GNOT: Thanks!"), "named tip with message")

	// A non-owner cannot withdraw.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, errNotOwner, func() { Withdraw(cross(cur), id) })

	// The owner withdraws exactly what was tipped, once.
	before := balance(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	Withdraw(cross(cur), id)
	uassert.Equal(t, int64(1100), balance(owner)-before)
	uassert.AbortsWithMessage(t, cur, errNothingToWithdraw, func() { Withdraw(cross(cur), id) })

	// New tips after a withdrawal can be withdrawn again.
	testing.SetRealm(testing.NewUserRealm(bob))
	send(50)
	Tip(cross(cur), id, "", "")
	before = balance(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	Withdraw(cross(cur), id)
	uassert.Equal(t, int64(50), balance(owner)-before)
}

func TestTipGuards(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateJar(cross(cur), "Jar", "")

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errPayment, func() { Tip(cross(cur), id, "", "") })
	testing.SetOriginSend(chain.Coins{{Denom: "other", Amount: 10}})
	uassert.AbortsWithMessage(t, cur, errPayment, func() { Tip(cross(cur), id, "", "") })
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10}, {Denom: "other", Amount: 10}})
	uassert.AbortsWithMessage(t, cur, errPayment, func() { Tip(cross(cur), id, "", "") })

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10}})
	uassert.AbortsWithMessage(t, cur, errName, func() { Tip(cross(cur), id, strings.Repeat("x", 41), "") })
	uassert.AbortsWithMessage(t, cur, errMessage, func() { Tip(cross(cur), id, "", strings.Repeat("x", 201)) })
	uassert.AbortsWithMessage(t, cur, errUnknown, func() { Tip(cross(cur), 9, "", "") })
	uassert.Equal(t, int64(0), jars[0].total)
}

func TestMarkdownIsEscaped(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateJar(cross(cur), "Jar", "")
	testing.SetRealm(testing.NewUserRealm(alice))
	send(10)
	Tip(cross(cur), id, "Eve", "[click](http://evil)")
	uassert.False(t, strings.Contains(Render("1"), "[click]("), "message cannot become a link")
}
