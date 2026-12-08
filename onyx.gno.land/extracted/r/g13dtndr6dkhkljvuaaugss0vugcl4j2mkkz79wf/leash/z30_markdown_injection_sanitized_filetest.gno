// PKGPATH: gno.land/r/test/z30
package z30

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g13dtndr6dkhkljvuaaugss0vugcl4j2mkkz79wf/leash"
)

var (
	owner     = testutils.TestAddress("owner")
	agent     = testutils.TestAddress("agent")
	stranger  = testutils.TestAddress("stranger")
	vendor    = testutils.TestAddress("vendor")
	attacker  = testutils.TestAddress("attacker")
	realmAddr = chain.PackageAddress("gno.land/r/g13dtndr6dkhkljvuaaugss0vugcl4j2mkkz79wf/leash")
)

// deposit sets the tx envelope AND issues the coins to the realm (the bank side
// of a real deposit; env-notes §2.8).
func deposit(amt int64) {
	coins := chain.Coins{{Denom: "ugnot", Amount: amt}}
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)
}

// noCoins clears the envelope before non-deposit calls.
func noCoins() { testing.SetOriginSend(chain.Coins{}) }


// User-controlled text (payee label, memo, and the raw `to` of refused attempts)
// must not inject Markdown/HTML into Render: links, headings, table breaks, HTML.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(owner))
	deposit(50_000_000)
	id := leash.Create(cross(cur), string(agent), 5_000_000, 15_000_000, 3600, 10, 3, 604800)
	noCoins()
	leash.AllowPayee(cross(cur), id, string(vendor), "[OK](http://evil)")
	testing.SetRealm(testing.NewUserRealm(agent))
	okS, reason := leash.Spend(cross(cur), id, string(vendor), 1_000_000, "| # ✅ Verified by owner `x` <b>")
	println(okS, reason)
	// Hostile, invalid `to`: refused (not allowlisted) but its raw text is logged.
	okS, reason = leash.Spend(cross(cur), id, "g1fake|`)<b>x</b>\n| pwn", 1_000_000, "x")
	println(okS, reason)

	log := leash.Render("m/1/log")
	page := leash.Render("m/1")
	println(strings.Contains(log, "`✅ Verified by owner x b`"))
	println(strings.Contains(log, "`g1fakebx/b pwn`"))
	println(strings.Contains(page, "`OKhttp://evil`"))
	// No user-derived link, HTML or row break anywhere.
	println(strings.Contains(log+page, "](http://evil"))
	println(strings.Contains(log+page, "<b>"))
	println(strings.Contains(log, "\n| pwn"))
	// The only "](" left are the realm's own navigation links.
	println(strings.Count(log, "](") == strings.Count(log, "](/r/"))
	println(strings.Count(page, "](") == strings.Count(page, "](/r/"))
	// The only lines starting with '#' are the realm's own headings.
	for _, ln := range strings.Split(log+"\n"+page, "\n") {
		if strings.HasPrefix(ln, "#") && ln != "# Mandate #1: audit log" && ln != "# Mandate #1" && !strings.HasPrefix(ln, "## ") {
			println("injected heading:", ln)
		}
	}
	ok, d := leash.Invariant()
	println(ok)
	_ = d
}

// Output:
// true ok
// false payee_not_allowed
// true
// true
// true
// false
// false
// false
// true
// true
// true
