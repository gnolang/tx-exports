// PKGPATH: gno.land/r/test/z3drain

// A compromised delegate hammers the vault with many small spends. The cap
// holds at exactly the period limit, every extra attempt is logged as a
// denial, and the vault keeps the rest.
package z3drain

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	tabwarden_v3 "gno.land/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden_v3"
)

func main(cur realm) {
	owner := testutils.TestAddress("patron")
	agent := testutils.TestAddress("compromised-bot")
	sink := testutils.TestAddress("attacker-sink")
	rAddr := chain.PackageAddress("gno.land/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden_v3")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := tabwarden_v3.OpenVault(cross(cur), "Ops budget")
	testing.IssueCoins(rAddr, chain.Coins{{"ugnot", 1_000_000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1_000_000}})
	tabwarden_v3.Deposit(cross(cur), id)
	testing.SetOriginSend(nil)
	tabwarden_v3.SetTab(cross(cur), id, agent, 100_000, 3600, 0)
	tabwarden_v3.AllowPayee(cross(cur), id, agent, sink) // even an allowed payee

	testing.SetRealm(testing.NewUserRealm(agent))
	ok, denied := 0, 0
	for i := 0; i < 30; i++ {
		if tabwarden_v3.Spend(cross(cur), id, sink, 7_000) == "ok" {
			ok++
		} else {
			denied++
		}
	}
	_, _, bal, _, allowedN, deniedN := tabwarden_v3.VaultInfo(id)
	println("allowed:", ok, "denied:", denied)
	println("sink got:", banker.NewReadonlyBanker().GetCoins(sink).String())
	println("vault balance:", bal, "counters:", allowedN, deniedN)
}

// Output:
// allowed: 14 denied: 16
// sink got: 98000ugnot
// vault balance: 902000 counters: 14 16
