// PKGPATH: gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/usercall
package usercall

import (
	"testing"

	"gno.land/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/journeyman"
)

func Greet(name string) string { return "Hello, " + name + "!" }

// A direct user call (previous realm is the user, not deployed code) is refused.
func main(cur realm) {
	testing.SetOriginCaller(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"))
	println(journeyman.SubmitGreet(cross(cur), Greet))
}

// Error:
// journeyman: submit from a realm you deployed (gno.land/r/<your-address>/...), not from MsgCall or MsgRun
