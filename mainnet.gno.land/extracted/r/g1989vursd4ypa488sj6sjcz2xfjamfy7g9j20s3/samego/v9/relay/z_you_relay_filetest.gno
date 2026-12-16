// PKGPATH: gno.land/r/demo/main

package main

import (
	"strings"
	"testing"

	"gno.land/r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego/v9"
	"gno.land/r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego/v9/relay"
)

// A Visit sent through the relay belongs to the person who signed it: the
// relay is only the caller in the middle.
func main(cur realm) {
	user := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	testing.SetRealm(testing.NewUserRealm(user))
	samego.Visit(cross(cur))
	relay.Visit(cross(cur))
	you := samego.Render("you/" + user.String())
	println(strings.Contains(you, "| Visit | 2 (1 through another realm) |"))
	home := samego.Render("")
	println(strings.Contains(home, "1 address has signed 2 transactions here"))
}

// Output:
// true
// true
