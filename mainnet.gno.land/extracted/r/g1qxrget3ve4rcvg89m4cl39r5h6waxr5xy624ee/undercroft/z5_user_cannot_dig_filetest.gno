// PKGPATH: gno.land/r/test/z5
// A person calling Dig directly is refused: rooms are realms.
package z5

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1qxrget3ve4rcvg89m4cl39r5h6waxr5xy624ee/undercroft"
)

type fake struct{}

func (f *fake) Look(v *undercroft.Visit) string { return "" }

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("mallory")))
	undercroft.Dig(cross(cur), 1, 0, "Fake", "", &fake{})
}

// Error:
// undercroft: Dig must be called by a room realm, from its init
