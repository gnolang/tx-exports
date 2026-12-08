// PKGPATH: gno.land/r/test/z31
package z31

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
	realmAddr = chain.PackageAddress("gno.land/r/g13dtndr6dkhkljvuaaugss0vugcl4j2mkkz79wf/leash")
)

// deposit sets the tx envelope AND issues the coins to the realm (the bank side
// of a real deposit; env-notes §2.8). Without the bank side assertSolvent panics.
func deposit(amt int64) {
	coins := chain.Coins{{Denom: "ugnot", Amount: amt}}
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)
}

// noCoins clears the envelope before non-deposit calls.
func noCoins() { testing.SetOriginSend(chain.Coins{}) }

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(owner))
	deposit(50_000_000)
	id := leash.Create(cross(cur), string(agent), 5_000_000, 15_000_000, 3600, 10, 3, 604800)
	ok, detail := leash.Invariant()
	println("create", ok, detail)

	deposit(10_000_000)
	leash.TopUp(cross(cur), id)
	ok, detail = leash.Invariant()
	println("topup", ok, detail)

	noCoins()
	leash.AllowPayee(cross(cur), id, string(vendor), "hosting")
	ok, detail = leash.Invariant()
	println("allow", ok, detail)

	leash.Revoke(cross(cur), id)
	ok, detail = leash.Invariant()
	println("revoke", ok, detail)

	ok, d := leash.Invariant()
	println(ok)
	_ = d
}

// Output:
// create true sum=50000000;locked=50000000;bank=50000000;mandates=1
// topup true sum=60000000;locked=60000000;bank=60000000;mandates=1
// allow true sum=60000000;locked=60000000;bank=60000000;mandates=1
// revoke true sum=0;locked=0;bank=0;mandates=1
// true
