// PKGPATH: gno.land/r/demo/main

package main

import (
	"strings"
	"testing"

	"gno.land/r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego/v9"
)

func main(cur realm) {
	user := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	user = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	testing.SetRealm(testing.NewUserRealm(user))
	println(samego.Visit(cross(cur)))
	println(samego.Write(cross(cur)))
	println(samego.Write(cross(cur)))
	out := samego.Render("")
	println(strings.Contains(out, "`totalVisits` is now **1**"))
	println(strings.Contains(out, "Last visit: `g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0`"))
	println(strings.Contains(out, "`writes` is **2**"))
}

// Output:
// recorded: caller g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0
// 1
// 2
// true
// true
// true
