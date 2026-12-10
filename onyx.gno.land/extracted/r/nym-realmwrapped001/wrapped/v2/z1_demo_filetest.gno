// PKGPATH: gno.land/r/test
package test

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	wrapped "gno.land/r/nym-realmwrapped001/wrapped/v2"
)

// A visitor with no season signs the open demo season; markdown in the line is escaped.
func main(cur realm) {
	guest := testutils.TestAddress("guest")
	testing.SetRealm(testing.NewUserRealm(guest))
	wrapped.SignDemo(cross(cur), "gm from the **tavern** | [x](https://evil)")

	println(wrapped.PersonaOf("demo", guest))
	println(wrapped.Signers("demo", ""))
	println(wrapped.Render(""))
	println(wrapped.Render("demo"))
	println(wrapped.Render("demo/visitor"))
	println(wrapped.Render("demo/" + guest.String()))
}

// Output:
// visitor
// 1
// # Realm Wrapped yearbook
//
// Your gno.land season, unwrapped, then signed on chain. Each address proves the persona and achievements from its own recap and leaves a line.
//
// - [demo](/r/nym-realmwrapped001/wrapped/v2:demo) · signers: 1
//
// # Season demo
//
// open to every address, no recap needed: sign with SignDemo · signers: 1
//
// | Persona | Signers |
// |---|---:|
// | [visitor](/r/nym-realmwrapped001/wrapped/v2:demo/visitor) | 1 |
//
// # visitor · season demo
//
// | Address | Achievements | Message |
// |---|---|---|
// | [g1va6k2u…mzm6](/r/nym-realmwrapped001/wrapped/v2:demo/g1va6k2um5ta047h6lta047h6lta047h6lcpmzm6) |  | gm from the \*\*tavern\*\* \| \[x\]\(https://evil\) |
//
// # g1va6k2u…mzm6 · season demo
//
// **Persona:** [visitor](/r/nym-realmwrapped001/wrapped/v2:demo/visitor)
//
// **Achievements:** none
//
// **Signed at block:** 123
//
// > gm from the \*\*tavern\*\* | \[x\]\(https://evil\)
