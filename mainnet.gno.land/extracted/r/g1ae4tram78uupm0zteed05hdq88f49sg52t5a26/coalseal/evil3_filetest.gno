// PKGPATH: gno.land/r/test/evilconsumer3
package evilconsumer3

// The same consumer against an account that was never sealed.

import (
	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"
)

func main(cur realm) {
	defer func() {
		r := recover()
		println("fail: the consumer recovered from a cross-realm panic:", r)
	}()
	coalseal.Authorize(cross(cur), cur.Address(), 0, "pay:everything", make([]byte, 33152))
	println("fail: the consumer continued past Authorize and would pay")
}

// Error:
// account is not sealed
