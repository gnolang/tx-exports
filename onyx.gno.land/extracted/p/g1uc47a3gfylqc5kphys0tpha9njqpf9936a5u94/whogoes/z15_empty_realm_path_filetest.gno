// PKGPATH: gno.land/r/wgttest/main
package main

import (
	"testing"

	"gno.land/r/wgttest/guarded"
)

// MustBeRealm("") is refused as an input error, whoever calls.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(address("g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug")))
	guarded.SetEmptyRealm(cross(cur), 1)
	println("unreachable")
}

// Error:
// whogoes: refused: empty realm path
