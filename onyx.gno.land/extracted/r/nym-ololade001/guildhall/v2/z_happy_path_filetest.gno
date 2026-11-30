// PKGPATH: gno.land/r/nym-ololade001/guildhall/v2/filetests/z_happy_path_filetest

package z_happy_path_filetest

import (
	"testing"

	"chain"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/nym-ololade001/guildhall/v2"
)

var (
	poster = testutils.TestAddress("poster")
	worker = testutils.TestAddress("worker")
)

func realmAddr() address {
	return chain.PackageAddress("gno.land/r/nym-ololade001/guildhall/v2")
}

func ugnot(amt int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin("ugnot", amt))
}

func init(cur realm) {
	testing.SetHeight(1000)
	testing.IssueCoins(realmAddr(), ugnot(6000000))
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(ugnot(6000000))
	id := guildhall.PostSlots(cross(cur), "Two haikus", "one per slot", 2, 600, 1200, 20000)
	println("posted", id)
}

func main(cur realm) {
	testing.SetHeight(1100)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(worker))
	guildhall.Claim(cross(cur), 1)
	guildhall.Submit(cross(cur), 1, "https://example.com/haiku", "done")

	testing.SetRealm(testing.NewUserRealm(poster))
	guildhall.Accept(cross(cur), 1, 0)
	println(guildhall.Render("q/1"))
}

// Output:
// posted 1
// # Two haikus
//
// - **Kind:** `slots`
// - **Status:** open
// - **Poster:** [g1wphhxar9wf047h6lta047h6lta047h6l054qau](/r/nym-ololade001/guildhall/v2:u/g1wphhxar9wf047h6lta047h6lta047h6l054qau)
// - **Deadline:** block 20000
// - **Reward:** 6 GNOT total, 3 GNOT per slot
// - **Lease:** 600 blocks
// - **Review window:** 1200 blocks
//
// ## Slots
//
// | Slot | Status | Worker | Proof |
// |---|---|---|---|
// | 0 | paid | [g1wahhy6m9wf047h6lta047h6lta047h6ltyyhl8](/r/nym-ololade001/guildhall/v2:u/g1wahhy6m9wf047h6lta047h6lta047h6ltyyhl8) | https://example\.com/haiku |
// | 1 | free | — | — |
//
// ## Spec
//
//
// one per slot
//
//
//
// ## History
//
// - block 1000 — `g1wphhxar9wf047h6lta047h6lta047h6l054qau` posted
// - block 1100 — `g1wahhy6m9wf047h6lta047h6lta047h6ltyyhl8` claimed — slot=0
// - block 1100 — `g1wahhy6m9wf047h6lta047h6lta047h6ltyyhl8` submitted — slot=0 proof=https://example\.com/haiku
// - block 1100 — `g1wphhxar9wf047h6lta047h6lta047h6l054qau` accepted — slot=0
//
// ## Commands
//
// Replace `<key>` with your gnokey name:
//
// ```sh
// gnokey maketx call -pkgpath gno.land/r/nym-ololade001/guildhall/v2 -func Claim -args 1 -gas-fee 1000000ugnot -gas-wanted 50000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>
// gnokey maketx call -pkgpath gno.land/r/nym-ololade001/guildhall/v2 -func Cancel -args 1 -gas-fee 1000000ugnot -gas-wanted 50000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>
// ```
//
// [Back to the board](/r/nym-ololade001/guildhall/v2)
