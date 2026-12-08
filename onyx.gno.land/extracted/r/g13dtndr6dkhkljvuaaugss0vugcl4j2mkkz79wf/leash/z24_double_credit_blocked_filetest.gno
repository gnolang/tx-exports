// PKGPATH: gno.land/r/test/z24
package z24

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
	// ONE 10 GNOT deposit reaches the bank, but Create runs twice with the same
	// envelope (the MsgRun double-credit shape). The second credit is insolvent.
	testing.SetRealm(testing.NewUserRealm(owner))
	deposit(10_000_000)
	id := leash.Create(cross(cur), string(agent), 5_000_000, 15_000_000, 3600, 10, 3, 604800)
	println(id)
	leash.Create(cross(cur), string(agent), 5_000_000, 15_000_000, 3600, 10, 3, 604800)
}

// Output:
// 1

// Error:
// leash: solvency check failed
