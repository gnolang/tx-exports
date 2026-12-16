// PKGPATH: gno.land/r/demo/main

package main

import (
	"strings"
	"testing"

	"gno.land/r/g1989vursd4ypa488sj6sjcz2xfjamfy7g9j20s3/samego/v9"
)

func main(cur realm) {
	alice := address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	bob := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.SetRealm(testing.NewUserRealm(alice))
	samego.Quiz(cross(cur), "same", "same", "same", "same", "same", "same", "same", "same")
	board := samego.Render("quiz")
	println(strings.Contains(board, "1 address has answered, 1 try in all."))
	card := samego.Render("quiz/" + alice.String())
	println(strings.Contains(card, "best of 1 try,"))
	println(strings.Contains(card, "| Missed | You said | What Gno does, computed now |"))
	println(strings.Contains(card, "| same | **won't compile**:"))
	// Bob scores higher later, so he moves above Alice on the board.
	testing.SetRealm(testing.NewUserRealm(bob))
	samego.Quiz(cross(cur), "same", "differs", "wont-compile", "same", "differs", "wont-compile", "same", "wont-compile")
	board = samego.Render("quiz")
	println(strings.Contains(board, "2 addresses have answered, 2 tries in all."))
	println(strings.Index(board, "g1jg8mtu") < strings.Index(board, "g1dmt3sa"))
	// Alice improves to a tie; Bob keeps first place for getting there first.
	testing.SetRealm(testing.NewUserRealm(alice))
	samego.Quiz(cross(cur), "same", "differs", "wont-compile", "same", "differs", "wont-compile", "same", "wont-compile")
	board = samego.Render("quiz")
	println(strings.Index(board, "g1jg8mtu") < strings.Index(board, "g1dmt3sa"))
	println(strings.Count(board, ":quiz/g1dmt3sa"))
}

// Output:
// true
// true
// true
// true
// true
// true
// true
// 1
