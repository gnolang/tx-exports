// PKGPATH: gno.land/r/wgttest/main
package main

import (
	"testing"

	"gno.land/r/wgttest/guarded"
	"gno.land/r/wgttest/lure"
)

const (
	owner    = address("g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug")
	stranger = address("g1lgzh4yj7xm32vr92ptq9uzmg9etnev3uxrwmrd")
)

func main(cur realm) {
	// The pattern the guards replace: an origin check lets the lure act as the owner.
	testing.SetRealm(testing.NewUserRealm(owner))
	lure.ClaimPintOrigin(cross(cur))
	println("origin-trusting admin after the lure:", guarded.State())
}

// Output:
// origin-trusting admin after the lure: 0 0 0 g1afhxh8kh6yh99gs6nagwk20xqr990yxmhtstys
