// PKGPATH: gno.land/r/demo/main

package main

import (
	"strings"
	"testing"

	"gno.land/r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego/v5"
)

func main(cur realm) {
	alice := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	testing.SetRealm(testing.NewUserRealm(alice))
	// All eight right: the answers the chain computes for the eight questions.
	println(samego.Quiz(cross(cur), "same", "differs", "wont-compile", "same", "differs", "wont-compile", "same", "wont-compile"))
	// A worse second try doesn't replace the best one.
	println(samego.Quiz(cross(cur), "same", "same", "same", "same", "same", "same", "same", "same"))
	card := samego.Render("quiz/" + alice.String())
	println(strings.Contains(card, "# 8 of 8 on the Same Go check"))
	println(strings.Contains(card, "best of 2 tries"))
	board := samego.Render("quiz")
	println(strings.Contains(board, "1 addresses have answered, 2 tries in all."))
	println(strings.Contains(board, "<gno-form exec=\"Quiz\">"))
}

// Output:
// You got 8 of 8. Your card: /r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego:quiz/g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0
// You got 3 of 8. Your card: /r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego:quiz/g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0
// true
// true
// true
// true
