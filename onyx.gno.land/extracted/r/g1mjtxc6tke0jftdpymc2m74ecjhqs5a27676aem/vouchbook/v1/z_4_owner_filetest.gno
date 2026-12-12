// PKGPATH: gno.land/r/test/z_4_owner
package z_4_owner

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/vouchbook/v1"
)

func init(cur realm) {
	a := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(a))
	vouchbook.AddSeed(cross(cur), a)
}

func main() {}

// Error:
// owner only
