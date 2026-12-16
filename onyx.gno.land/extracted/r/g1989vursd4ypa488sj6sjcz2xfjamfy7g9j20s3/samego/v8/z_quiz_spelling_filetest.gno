// PKGPATH: gno.land/r/demo/main

package main

import (
	"testing"

	"gno.land/r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego/v8"
)

func main(cur realm) {
	alice := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	testing.SetRealm(testing.NewUserRealm(alice))
	// The form sends "won't compile"; gnokey users may type wont-compile.
	println(samego.Quiz(cross(cur), "same", "differs", "won't compile", "same", "differs", "wont-compile", "same", "won't compile"))
}

// Output:
// You got 8 of 8. Your card: /r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego:quiz/g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0
