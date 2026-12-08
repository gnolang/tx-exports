// PKGPATH: gno.land/r/test/z14
package z14

import (
	"chain"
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


// Sliding window, not fixed buckets: a fixed 60 s window would reset at t=60 s
// and allow 15 GNOT at t≈55 s plus 15 GNOT at t≈65 s (2x the cap in 10 s).
// With a sliding window the t≈55 s spend still counts at t≈65 s.
// testing.SkipHeights(n) advances n heights and n*5 s (env-notes §3).
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(owner))
	deposit(50_000_000)
	id := leash.Create(cross(cur), string(agent), 15_000_000, 15_000_000, 60, 10, 3, 604800)
	noCoins()
	leash.AllowPayee(cross(cur), id, string(vendor), "hosting")
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SkipHeights(11) // t = +55 s
	okS, reason := leash.Spend(cross(cur), id, string(vendor), 15_000_000, "burst 1")
	println(okS, reason)
	testing.SkipHeights(2) // t = +65 s, past a fixed-window boundary at +60 s
	okS, reason = leash.Spend(cross(cur), id, string(vendor), 15_000_000, "burst 2")
	println(okS, reason)
	testing.SkipHeights(11) // t = +120 s, past 55 + 60 s: the first spend has aged out
	okS, reason = leash.Spend(cross(cur), id, string(vendor), 15_000_000, "later")
	println(okS, reason)
	ok, d := leash.Invariant()
	println(ok)
	_ = d
}

// Output:
// true ok
// false window_exhausted
// true ok
// true
