// PKGPATH: gno.land/r/test/z25
package z25

import (
	"chain"
	"chain/banker"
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
	noCoins()
	rb := banker.NewReadonlyBanker()
	before := rb.GetCoin(owner, "ugnot")
	leash.Revoke(cross(cur), id)
	after := rb.GetCoin(owner, "ugnot")
	println("owner_delta", after-before)
	println(leash.Summary(id))
	ok, detail := leash.Invariant()
	println(ok, detail)
}

// Output:
// owner_delta 50000000
// id=1;status=revoked;pause_cause=;owner=g1damkuetjta047h6lta047h6lta047h6lwwxf76;agent=g1v9nk2mn5ta047h6lta047h6lta047h6lphdy24;balance=0;window_spent=0;window_cap=15000000;per_tx_cap=5000000;window_secs=3600;tx_in_window=0;max_tx=10;denials_in_window=0;trip_after=3;expires_unix=1235172690;total_spent=0;spend_count=0;total_denied=0;blocked_inactive=0;payees=0
// true sum=0;locked=0;bank=0;mandates=1
