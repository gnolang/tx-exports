// PKGPATH: gno.land/r/test/z18
package z18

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


// field extracts one key from the ';'-separated Summary line.
func field(sum, k string) string {
	for _, kv := range strings.Split(sum, ";") {
		if strings.HasPrefix(kv, k+"=") {
			return kv
		}
	}
	return k + "=?"
}

// After a trip, further attempts are refused with mandate_paused and only
// counted (O(1)); they are NOT logged, so an attacker cannot flush the forensic
// ring that shows how the breaker tripped.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(owner))
	deposit(50_000_000)
	id := leash.Create(cross(cur), string(agent), 5_000_000, 15_000_000, 3600, 10, 3, 604800)
	noCoins()
	leash.AllowPayee(cross(cur), id, string(vendor), "hosting")
	testing.SetRealm(testing.NewUserRealm(agent))
	for i := 0; i < 3; i++ {
		leash.Spend(cross(cur), id, string(attacker), 1_000_000, "probe")
	}
	for i := 0; i < 5; i++ {
		okS, reason := leash.Spend(cross(cur), id, string(vendor), 1_000_000, "after trip")
		println(okS, reason)
	}
	println(strings.Contains(leash.Render("m/1/log"), "Newest 3 of 3 logged attempts."))
	println(field(leash.Summary(id), "blocked_inactive"))
	ok, d := leash.Invariant()
	println(ok)
	_ = d
}

// Output:
// false mandate_paused
// false mandate_paused
// false mandate_paused
// false mandate_paused
// false mandate_paused
// true
// blocked_inactive=5
// true
