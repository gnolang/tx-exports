// PKGPATH: gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/greet1
package greet1

import (
	"testing"

	"gno.land/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/journeyman"
)

func Greet(name string) string { return "Hello, " + name + "!" }

func main(cur realm) {
	testing.SetOriginCaller(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/greet1"))
	println(journeyman.SubmitGreet(cross(cur), Greet))
	println(journeyman.RankOf(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")), journeyman.HasSolved(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"), "greet"))
	// passing again does not double count
	println(journeyman.SubmitGreet(cross(cur), Greet))
	np, na, ns := journeyman.Stats()
	println(np, na, ns)
}

// Output:
// PASS greet (5/5 cases) · first in the guild to pass it · rank: Apprentice
// Apprentice true
// PASS greet (5/5 cases) · rank: Apprentice
// 1 2 2
