// PKGPATH: gno.land/r/test/z27
package z27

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

// Past its TTL the mandate refuses spends (mandate_expired, persisted lazily by
// Spend), but the owner can still Revoke and get the remaining balance back.
// testing.SkipHeights(13) advances 65 s, past the 60 s TTL.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(owner))
	deposit(50_000_000)
	id := leash.Create(cross(cur), string(agent), 5_000_000, 15_000_000, 3600, 10, 3, 60)
	noCoins()
	leash.AllowPayee(cross(cur), id, string(vendor), "hosting")
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SkipHeights(13)
	okS, reason := leash.Spend(cross(cur), id, string(vendor), 1_000_000, "too late")
	println(okS, reason)
	println(field(leash.Summary(id), "status"))
	testing.SetRealm(testing.NewUserRealm(owner))
	leash.Revoke(cross(cur), id)
	sum := leash.Summary(id)
	println(field(sum, "status") + ";" + field(sum, "balance"))
	ok, d := leash.Invariant()
	println(ok)
	println(d) // bank=0: the refund left the realm
}

// Output:
// false mandate_expired
// status=expired
// status=revoked;balance=0
// true
// sum=0;locked=0;bank=0;mandates=1
