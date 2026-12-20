// PKGPATH: gno.land/r/test/front
package front

import (
	"testing"

	"gno.land/r/g1unc25ej2kxl7c26yqgvnxzwuwjctcjqll7nlyu/headcount"
	"gno.land/r/g1unc25ej2kxl7c26yqgvnxzwuwjctcjqll7nlyu/well"
)

// A user calls this realm, which calls the well, which calls Headcount.
// The call is counted for the well (the realm that reported it) and for
// the user at the top of the chain, not for this realm in the middle.
func Wish(cur realm) {
	well.Toss(cross(cur))
}

func main(cur realm) {
	alice := address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	testing.SetRealm(testing.NewUserRealm(alice))
	Wish(cross(cur))

	const wellPath = "gno.land/r/g1unc25ej2kxl7c26yqgvnxzwuwjctcjqll7nlyu/well"
	println("well users:", headcount.Users(wellPath))
	println("well saw alice:", headcount.Seen(wellPath, alice))
	println("front counted:", headcount.Has("gno.land/r/test/front"))
	println("toss:", headcount.LabelCalls(wellPath, "toss"))
}

// Output:
// well users: 1
// well saw alice: true
// front counted: false
// toss: 1
