// PKGPATH: gno.land/r/wgttest/main
package main

import (
	"testing"

	"gno.land/r/wgttest/guarded"
	"gno.land/r/wgttest/hop"
)

// MustBeCaller(want) with a realm's derived address: that realm passes, a user
// calling directly does not.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(address("g1lgzh4yj7xm32vr92ptq9uzmg9etnev3uxrwmrd")))
	hop.SetByHopAddr(cross(cur), 8)
	println("hop realm as the wanted caller:", guarded.State())
	guarded.SetByHopAddr(cross(cur), 9)
	println("unreachable")
}

// Output:
// hop realm as the wanted caller: 8 0 0 g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug

// Error:
// whogoes: refused: not the caller
