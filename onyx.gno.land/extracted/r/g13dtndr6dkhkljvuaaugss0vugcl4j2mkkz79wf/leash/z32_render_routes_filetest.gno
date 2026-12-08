// PKGPATH: gno.land/r/test/z32
package z32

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


// Every Render route returns its page; unknown paths return 404 (never panic).
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(owner))
	deposit(50_000_000)
	id := leash.Create(cross(cur), string(agent), 5_000_000, 15_000_000, 3600, 10, 3, 604800)
	noCoins()
	leash.AllowPayee(cross(cur), id, string(vendor), "hosting")
	testing.SetRealm(testing.NewUserRealm(agent))
	okS, reason := leash.Spend(cross(cur), id, string(vendor), 1_000_000, "INV-1")
	println(okS, reason)
	home := leash.Render("")
	println(strings.Contains(home, "Leash"), strings.Contains(home, "Solvency"))
	m := leash.Render("m/1")
	println(strings.Contains(m, "ACTIVE"), strings.Contains(m, "█"))
	println(strings.Contains(leash.Render("m/1/log"), "✅"))
	println(strings.Contains(leash.Render("nope"), "404"))
	ok, d := leash.Invariant()
	println(ok)
	_ = d
}

// Output:
// true ok
// true true
// true true
// true
// true
// true
