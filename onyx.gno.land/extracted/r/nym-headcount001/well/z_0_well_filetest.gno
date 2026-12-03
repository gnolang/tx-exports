// PKGPATH: gno.land/r/test/visitor
package visitor

import (
	"strings"
	"testing"

	"gno.land/r/nym-headcount001/headcount"
	"gno.land/r/nym-headcount001/well"
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")))
	well.Toss(cross(cur))
	well.Toss(cross(cur))
	println("peek:", well.Peek(cross(cur)))

	const path = "gno.land/r/nym-headcount001/well"
	println("people:", headcount.Users(path), "calls:", headcount.Calls(path))
	println("toss:", headcount.LabelCalls(path, "toss"), "peek:", headcount.LabelCalls(path, "peek"))
	page := well.Render("")
	println(strings.Contains(page, "**2 coins** are in the well, from **1 person**"))
	println(strings.Contains(page, `href="/r/nym-headcount001/well$help&func=Toss"`))
	println(strings.Contains(page, `href="/r/nym-headcount001/headcount/board:r/nym-headcount001/well"`))
}

// Output:
// peek: 2
// people: 1 calls: 3
// toss: 2 peek: 1
// true
// true
// true
