// PKGPATH: gno.land/r/test/z_3_self
package z_3_self

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/vouchbook/v1"
)

func init(cur realm) {
	a := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(a))
	vouchbook.Vouch(cross(cur), a)
}

func main() {}

// Error:
// you cannot vouch for yourself
