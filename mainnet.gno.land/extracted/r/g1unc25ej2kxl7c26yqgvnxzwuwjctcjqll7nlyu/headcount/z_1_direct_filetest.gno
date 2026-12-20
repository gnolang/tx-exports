// PKGPATH: gno.land/r/test/direct
package direct

import (
	"testing"

	"gno.land/r/g1unc25ej2kxl7c26yqgvnxzwuwjctcjqll7nlyu/headcount"
)

// A wallet calling Hit directly has no realm to be counted for.
func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")))
	headcount.Hit(cross(cur))
}

// Error:
// headcount: call Hit from inside a realm function, not from a wallet
