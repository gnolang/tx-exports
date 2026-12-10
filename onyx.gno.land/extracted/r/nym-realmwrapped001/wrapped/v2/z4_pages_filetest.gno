// PKGPATH: gno.land/r/test
package test

import (
	"strconv"
	"testing"

	"gno.land/p/nt/testutils/v0"
	wrapped "gno.land/r/nym-realmwrapped001/wrapped/v2"
)

// A persona's signers are listed 50 a page, with links between pages.
func main(cur realm) {
	for i := 0; i < 51; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("visitor" + strconv.Itoa(i))))
		wrapped.SignDemo(cross(cur), "")
	}
	println(wrapped.Signers("demo", "visitor"))
	println(wrapped.Render("demo/visitor?page=2"))
	println(wrapped.Render("demo/visitor?page=3"))
}

// Output:
// 51
// # visitor · season demo
//
// | Address | Achievements | Message |
// |---|---|---|
// | [g1we5hx6…xf0z](/r/nym-realmwrapped001/wrapped/v2:demo/g1we5hx6t5daerzwzlta047h6lta047h6l57xf0z) |  |  |
//
// Page 2 of 2 · [← previous](/r/nym-realmwrapped001/wrapped/v2:demo/visitor?page=1)
//
// # visitor · season demo
//
// No page 3: there are 2.
