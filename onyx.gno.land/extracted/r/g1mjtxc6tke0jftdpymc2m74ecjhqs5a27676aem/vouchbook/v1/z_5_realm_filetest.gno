// PKGPATH: gno.land/r/test/z_5_realm
package z_5_realm

import (
	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1mjtxc6tke0jftdpymc2m74ecjhqs5a27676aem/vouchbook/v1"
)

// A realm (not a person) tries to vouch.
func main(cur realm) {
	vouchbook.Vouch(cross(cur), testutils.TestAddress("alice"))
}

// Error:
// only people can vouch, not realms or scripts
