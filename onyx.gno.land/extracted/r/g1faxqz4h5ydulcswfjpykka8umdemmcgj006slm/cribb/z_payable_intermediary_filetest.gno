// PKGPATH: gno.land/r/attacker/wrapper
package wrapper

import (
	"chain"
	"testing"

	cribb "gno.land/r/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"
)

// A real intermediary code realm (gno.land/r/attacker/wrapper) receives the
// user's coins and then calls Cribb's payable entry points through a genuine
// cross-realm call (no testing.SetRealm caller injection). Each must be
// rejected by the IsUserCall() guard before the envelope is read.
func main(cur realm) {
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000_000}})

	println("Supply:", revive(func() { cribb.Supply(cross(cur), 1, 0) }))
	println("Repay:", revive(func() { cribb.Repay(cross(cur), 1) }))
	println("Liquidate:", revive(func() { cribb.Liquidate(cross(cur), 1, address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"), 0) }))
}

// Output:
// Supply: cribb: payable functions must be called directly by a user (maketx call)
// Repay: cribb: payable functions must be called directly by a user (maketx call)
// Liquidate: cribb: payable functions must be called directly by a user (maketx call)
