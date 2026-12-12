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
	testing.SetRealm(testing.NewUserRealm(stranger))
	hop.SetDirect(cross(cur), 3)
	println("unreachable")
}

// Error:
// whogoes: refused: not a direct user call
