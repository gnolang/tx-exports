// PKGPATH: gno.land/r/wgttest/main
package main

import (
	"testing"

	"gno.land/r/wgttest/hop"
)

const (
	owner    = address("g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug")
	stranger = address("g1lgzh4yj7xm32vr92ptq9uzmg9etnev3uxrwmrd")
)

func main(cur realm) {
	// hop hands its own realm value to guarded, which checks it: not current there.
	testing.SetRealm(testing.NewUserRealm(owner))
	hop.PassRealm(cross(cur))
	println("unreachable")
}

// Error:
// whogoes: refused: stale realm value
