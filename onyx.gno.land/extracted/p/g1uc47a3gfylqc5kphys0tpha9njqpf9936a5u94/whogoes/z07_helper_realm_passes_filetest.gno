// PKGPATH: gno.land/r/wgttest/main
package main

import (
	"testing"

	"gno.land/r/wgttest/guarded"
	"gno.land/r/wgttest/helper"
)

const (
	owner    = address("g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug")
	stranger = address("g1lgzh4yj7xm32vr92ptq9uzmg9etnev3uxrwmrd")
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(stranger))
	helper.Set(cross(cur), 5)
	println("trusted helper, MustBeRealm:", guarded.State())
}

// Output:
// trusted helper, MustBeRealm: 0 5 0 g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug
