// PKGPATH: gno.land/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/impostor
package impostor

import (
	"testing"

	"gno.land/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/journeyman"
)

func Greet(name string) string { return "Hello, " + name + "!" }

// Signed by L, but the realm lives in someone else's namespace.
func main(cur realm) {
	testing.SetOriginCaller(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/impostor"))
	println(journeyman.SubmitGreet(cross(cur), Greet))
}

// Error:
// journeyman: the submitting realm must live under gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/
