// PKGPATH: gno.land/r/test
package test

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	wrapped "gno.land/r/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/wrapped/v1"
)

// Only the admin posts a season root: anyone else is refused.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("stranger")))
	wrapped.SetRoot(cross(cur), "s1", "87865ae975d4e37168c100e7605e67772ccabc3385e835b0c483a9e8b1bcbbf6", "2026-12-10", 2178968, "realm-hopper=445", false)
}

// Error:
// admin only
