// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v4/filetests/z_hostile_allow_filetest

package z_hostile_allow_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"

	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v4"
)

// The attack from the 12 Dec review: a "realm path" that closes the link on
// the senders page and adds an image of its own. It's refused outright.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("mallory")))
	bell.Allow(cross(cur), `gno.land/r/x)![a](https://evil.example/p.png`)
}

// Error:
// bellcote: sender must be a realm path like gno.land/r/...
