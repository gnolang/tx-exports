// PKGPATH: gno.land/r/test/depositor
package depositor

// SEND: 5000ugnot

import (
	"chain"
	"testing"

	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sgvault"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sightglass"
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")))
	println(sgvault.Open())
	sgvault.Deposit(cross(cur))
	// The deposit is booked but its coins haven't reached the vault: in a
	// filetest the SEND lands on this test realm. The vault's own check
	// catches the gap.
	println(sightglass.Preview(sgvault.Self))
	// On chain the sent coins land on the called realm; do that by hand.
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sgvault"), chain.Coins{{"ugnot", 5000}})
	println(sightglass.Preview(sgvault.Self))
}

// Output:
// true
// FAIL: owes 5000, holds 0 ugnot
// PASS: owes 5000, holds 5000 ugnot
