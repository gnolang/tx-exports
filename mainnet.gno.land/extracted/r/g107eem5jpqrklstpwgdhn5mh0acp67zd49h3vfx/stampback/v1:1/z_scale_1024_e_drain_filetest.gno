// PKGPATH: gno.land/r/test/scale
package scale

import (
	"strconv"
	"testing"

	"gno.land/p/nt/testutils/v0"
	stampback "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"
)

var text = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"

func rcpt(i int) address   { return testutils.TestAddress("rcpt-" + strconv.Itoa(i)) }
func sender(i int) address { return testutils.TestAddress("sender-" + strconv.Itoa(i)) }

func post(cur realm, from, to address) uint64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return stampback.Post(cross(cur), to, text, 1)
}

func pickUp(cur realm, to address, id uint64) {
	testing.SetRealm(testing.NewUserRealm(to))
	stampback.PickUp(cross(cur), id)
}

func main(cur realm) {
	for i := 0; i < 1024; i++ {
		post(cur, sender((i/32)%32), rcpt(i%32))
	}
	x := post(cur, testutils.TestAddress("newcomer"), rcpt(0))
	_ = x
	pickUp(cur, rcpt(0), x)
	testing.SkipHeights(720) // the postcards expire
	for i := 0; i < 1024; i++ {
		id := uint64(i + 1)
		switch i % 4 {
		case 0, 1:
			pickUp(cur, rcpt(i%32), id)
		case 2:
			testing.SetRealm(testing.NewUserRealm(sender((i / 32) % 32)))
			stampback.Reclaim(cross(cur), rcpt(i%32), id)
		case 3:
			if i < 4 {
				testing.SkipHeights(24 * 720) // grace ends: anyone may sweep
			}
			testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("sweeper")))
			stampback.Sweep(cross(cur), rcpt(i%32), id)
		}
	}
	if stampback.Waiting(rcpt(0)) != 0 {
		panic("not drained")
	}
	println("ok")
}

// Output:
// ok

// Gas:
// 10397440683

// Storage:
// gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1: 57
// gno.land/r/test/scale: 0
