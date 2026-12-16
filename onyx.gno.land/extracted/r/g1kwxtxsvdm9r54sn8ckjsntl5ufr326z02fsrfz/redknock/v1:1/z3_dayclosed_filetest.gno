// PKGPATH: gno.land/r/test/redknocklate
package redknocklate

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/v1"
)

// A run for two days ago is refused before any replay. Realm spec 4.10.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("frank")))
	redknock.SubmitRun(cross(cur), redknock.Today()-2, "a", 0)
}

// Error:
// redknock: day closed
