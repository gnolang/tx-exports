// PKGPATH: gno.land/r/wgttest/main
package main

import (
	"testing"

	"gno.land/r/wgttest/helper"
)

const (
	owner    = address("g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug")
	stranger = address("g1lgzh4yj7xm32vr92ptq9uzmg9etnev3uxrwmrd")
)

func main(cur realm) {
	// helper -> relay -> guarded: the immediate caller is relay, not helper.
	testing.SetRealm(testing.NewUserRealm(owner))
	helper.ViaRelay(cross(cur), 5)
	println("unreachable")
}

// Error:
// whogoes: refused: not the realm
