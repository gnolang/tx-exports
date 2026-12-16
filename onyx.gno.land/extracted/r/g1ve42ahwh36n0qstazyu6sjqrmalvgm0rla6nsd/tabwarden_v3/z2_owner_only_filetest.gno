// PKGPATH: gno.land/r/test/z2owneronly

// A delegate who tries to withdraw the vault to itself is rejected, and the
// whole transaction reverts.
package z2owneronly

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	tabwarden_v3 "gno.land/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden_v3"
)

func main(cur realm) {
	owner := testutils.TestAddress("patron")
	agent := testutils.TestAddress("shopping-bot")
	testing.SetRealm(testing.NewUserRealm(owner))
	id := tabwarden_v3.OpenVault(cross(cur), "Household")
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden_v3"), chain.Coins{{"ugnot", 1000}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	tabwarden_v3.Deposit(cross(cur), id)
	tabwarden_v3.SetTab(cross(cur), id, agent, 500, 3600, 0)

	testing.SetRealm(testing.NewUserRealm(agent))
	tabwarden_v3.Withdraw(cross(cur), id, 1000)
}

// Error:
// tabwarden: only the vault owner can do this
