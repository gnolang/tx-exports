// PKGPATH: gno.land/r/test/shop
package shop

import (
	"testing"

	"gno.land/r/g1unc25ej2kxl7c26yqgvnxzwuwjctcjqll7nlyu/headcount"
)

const self = "gno.land/r/test/shop"

// Buy is a realm function that wants to be counted.
func Buy(cur realm) {
	headcount.Hit(cross(cur))
}

func main(cur realm) {
	alice := address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	bob := address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu")

	testing.SetRealm(testing.NewUserRealm(alice))
	Buy(cross(cur))
	Buy(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	Buy(cross(cur))

	println("counted:", headcount.Has(self))
	println("calls:", headcount.Calls(self))
	println("users:", headcount.Users(self))
	println("alice seen:", headcount.Seen(self, alice))
	println("stranger seen:", headcount.Seen(self, address("g1wdhhyatpwa047h6lta047h6lta047h6lmmjkny")))
	_, _, days, calls, ok := headcount.Visitor(self, alice)
	println("alice:", days, calls, ok)
	println("active today:", headcount.Active(self, 1))
}

// Output:
// counted: true
// calls: 3
// users: 2
// alice seen: true
// stranger seen: false
// alice: 1 2 true
// active today: 2
