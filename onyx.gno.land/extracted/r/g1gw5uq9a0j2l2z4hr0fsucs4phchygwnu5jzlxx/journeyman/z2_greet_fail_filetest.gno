// PKGPATH: gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/greet1
package greet1

import (
	"strings"
	"testing"

	"gno.land/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/journeyman"
)

func Greet(name string) string { return "hello " + name }

func main(cur realm) {
	testing.SetOriginCaller(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/greet1"))
	v := journeyman.SubmitGreet(cross(cur), Greet)
	println(strings.HasPrefix(v, "FAIL greet (0/5 cases): input \""))
	println(strings.Contains(v, "want \"Hello, "), strings.Contains(v, "got \"hello "))
	println(journeyman.RankOf(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")), journeyman.SolvedCount(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")))
	page := journeyman.Render("player/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	println(strings.Contains(page, "Last failure: FAIL greet"))
}

// Output:
// true
// true true
// Visitor 0
// true
