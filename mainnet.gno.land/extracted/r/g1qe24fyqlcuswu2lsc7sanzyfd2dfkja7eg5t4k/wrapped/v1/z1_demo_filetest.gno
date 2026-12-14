// PKGPATH: gno.land/r/test
package test

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	wrapped "gno.land/r/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/wrapped/v1"
)

// A visitor with no season signs the open demo season and gets a card, which any realm can show.
func main(cur realm) {
	guest := testutils.TestAddress("guest")
	testing.SetRealm(testing.NewUserRealm(guest))
	wrapped.SignDemo(cross(cur), "gm from the **tavern** | [x](https://evil)")

	println(wrapped.PersonaOf("demo", guest))
	println(wrapped.Signers("demo", ""))
	println(strings.HasPrefix(wrapped.CardOf("demo", guest, 230), "![Visitor card](data:image/svg+xml;charset=utf-8,"))
	page := wrapped.Render("demo/" + guest.String())
	println(page[strings.Index(page, "\n> "):]) // the line, escaped, and the rest
}

// Output:
// visitor
// 1
// true
//
// > gm from the \*\*tavern\*\* | \[x\]\(https://evil\)
//
// **Persona:** Visitor
//
// **Achievements:** none
//
// **Signed at block:** 123
//
// Yours? [Take it back](/r/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/wrapped/v1$help&func=Unsign&seasonID=demo), and its storage deposit returns to your wallet.
