// PKGPATH: gno.land/r/test/capreached
package capreached

import (
	"strconv"
	"testing"

	shingle "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
)

const op address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(op))
	for i := 0; i <= 5; i++ {
		shingle.RequestDraft(cross(cur), "gno.land/r/demo/cap"+strconv.Itoa(i))
	}
}

// Error:
// shingle: daily request cap reached
