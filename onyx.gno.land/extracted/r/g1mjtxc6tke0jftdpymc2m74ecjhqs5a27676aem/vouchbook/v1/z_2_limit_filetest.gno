// PKGPATH: gno.land/r/test/z_2_limit
package z_2_limit

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/vouchbook/v1"
)

func init(cur realm) {
	a := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(a))
	vouchbook.Vouch(cross(cur), testutils.TestAddress("x1"))
	vouchbook.Vouch(cross(cur), testutils.TestAddress("x2"))
	vouchbook.Vouch(cross(cur), testutils.TestAddress("x3"))
	vouchbook.Vouch(cross(cur), testutils.TestAddress("x4"))
}

func main() {}

// Error:
// you already gave 3 vouches; unvouch someone first
