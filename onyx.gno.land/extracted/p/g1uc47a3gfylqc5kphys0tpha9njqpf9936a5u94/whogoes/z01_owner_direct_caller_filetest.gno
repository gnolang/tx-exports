// PKGPATH: gno.land/r/wgttest/main
package main

import (
	"testing"

	"gno.land/r/wgttest/guarded"
)

const (
	owner    = address("g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug")
	stranger = address("g1lgzh4yj7xm32vr92ptq9uzmg9etnev3uxrwmrd")
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(owner))
	guarded.SetCaller(cross(cur), 7)
	println("owner direct, MustBeCaller:", guarded.State())
}

// Output:
// owner direct, MustBeCaller: 7 0 0 g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug
