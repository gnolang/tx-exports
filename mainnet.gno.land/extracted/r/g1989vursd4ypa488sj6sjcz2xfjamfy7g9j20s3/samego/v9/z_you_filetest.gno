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
	samego.Visit(cross(cur))
	samego.Visit(cross(cur))
	samego.Write(cross(cur))
	samego.Recheck(cross(cur))
	samego.Quiz(cross(cur), "same", "differs", "won't compile", "same", "differs", "won't compile", "same", "same")
	you := samego.Render("you/" + alice.String())
	println(strings.Contains(you, "# What `g1dmt3sa…3xc0` did here"))
	println(strings.Contains(you, "| Visit | 2 |"))
	println(strings.Contains(you, "| Write | 1 |"))
	println(strings.Contains(you, "| Recheck | 1 |"))
	println(strings.Contains(you, "| Eight-question check | 1 try, best 7 of 8 |"))
	println(strings.Contains(you, ":quiz/g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0)"))
	// Someone who has done nothing gets the ways to start.
	none := samego.Render("you/" + bob.String())
	println(strings.Contains(none, "hasn't sent a transaction here yet"))
	// The home page counts the addresses that have used it.
	home := samego.Render("")
	println(strings.Contains(home, "1 address has signed 5 transactions here"))
}

// Output:
// true
// true
// true
// true
// true
// true
// true
// true
