// PKGPATH: gno.land/r/test/z07
package z07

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
	// I1: a realm between the signer and Leash is rejected, even when the tx
	// origin signer is the agent (a relay/phishing realm calling Spend).
	testing.SetRealm(testing.NewUserRealm(owner))
	deposit(50_000_000)
	id := leash.Create(cross(cur), string(agent), 5_000_000, 15_000_000, 3600, 10, 3, 604800)
	noCoins()
	testing.SetOriginCaller(agent)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/relay"))
	leash.Spend(cross(cur), id, string(vendor), 1_000_000, "relayed")
}

// Error:
// leash: caller must be a user account, not a realm
