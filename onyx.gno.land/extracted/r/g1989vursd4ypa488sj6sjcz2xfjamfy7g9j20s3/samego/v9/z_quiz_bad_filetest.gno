// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"

	"gno.land/r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego/v9"
)

func main(cur realm) {
	alice := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	testing.SetRealm(testing.NewUserRealm(alice))
	samego.Quiz(cross(cur), "same", "maybe", "same", "same", "same", "same", "same", "same")
}

// Error:
// question 2: answer same, differs or won't compile, not "maybe"
