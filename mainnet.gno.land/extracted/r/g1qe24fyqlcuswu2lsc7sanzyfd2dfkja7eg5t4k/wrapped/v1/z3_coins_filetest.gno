// PKGPATH: gno.land/r/test
package test

import (
	"chain"
	"testing"

	"gno.land/p/nt/testutils/v0"
	wrapped "gno.land/r/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/wrapped/v1"
)

// Coins sent with a call are refused, so none can end up stuck in the realm.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("generous")))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1_000_000}})
	wrapped.SignDemo(cross(cur), "a tip")
}

// Error:
// this realm takes no coins
