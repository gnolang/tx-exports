// PKGPATH: gno.land/r/demo/main

package main

import (
	"strings"
	"testing"

	"gno.land/r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego/v7"
)

func main(cur realm) {
	alice := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	testing.SetRealm(testing.NewUserRealm(alice))
	println(strings.HasPrefix(samego.Recheck(cross(cur)), "rechecked: 57 of 63 give the same answer; Gno's answers "))
	testing.SkipHeights(5)
	println(strings.Contains(samego.Recheck(cross(cur)), "unchanged since the first recheck"))
	home := samego.Render("")
	println(strings.Contains(home, "## Rechecked in a transaction"))
	println(strings.Contains(home, "Rechecked 2 times. Gno's answers were the same every time."))
	println(strings.Count(home, "| g1dmt3sa…3xc0 |"))
}

// Output:
// true
// true
// true
// true
// 2
