// PKGPATH: gno.land/r/test/mitm
package mitm

// Security check: a realm in the middle forwards a call to SupplyNative while
// the user's coins were sent to the middle realm, not to the pool. The pool
// must refuse to credit coins it never received.

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"

	"gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/pool"
)

func main(cur realm) {
	eve := testutils.TestAddress("eve")
	testing.SetOriginCaller(eve)
	testing.SetOriginSend(chain.Coins{{"ugnot", 50_000_000}})
	pool.SupplyNative(cross(cur))
}

// Error:
// sent ugnot was not received by the pool
