// PKGPATH: gno.land/r/test/redknocknofirst
package redknocknofirst

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/v1"
)

// FinishRun takes nothing but the caller's address, so with no first part
// waiting there is nothing to check and nothing is stored. Realm spec 4.12.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("hana")))
	redknock.FinishRun(cross(cur))
}

// Error:
// redknock: no run to finish
