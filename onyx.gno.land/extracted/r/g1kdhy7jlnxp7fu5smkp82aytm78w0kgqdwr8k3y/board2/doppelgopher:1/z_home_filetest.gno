// PKGPATH: gno.land/r/doppelgopher/main

package main

import (
	"testing"

	"gno.land/r/doppelgopher/doppelgopher"
)

func main(cur realm) {
	// Filetests cannot act as the deployer, so no official runner exists here:
	// every run below comes from an unofficial runner. Official pages are in render_test.gno.
	bob := address("g1u7y667z64x2h7vc6fmpcprgey4ck233jaww9zq")
	testing.SetRealm(testing.NewUserRealm(bob))
	doppelgopher.Submit(cross(cur), "lang", "v1.8.1", "1111111111111111111111111111111111111111", "go1.27.4", 4, 100, "slice-cap:99")
	doppelgopher.Submit(cross(cur), "persist", "v1.8.1", "1111111111111111111111111111111111111111", "", 5, 50, "")

	println(doppelgopher.Render(""))
}

// Output:
// **Overview** | [Releases](/r/doppelgopher/doppelgopher:releases) | [Differences](/r/doppelgopher/doppelgopher:differences) | [About](/r/doppelgopher/doppelgopher:about)
//
// # Doppelgopher scoreboard
//
// Doppelgopher is a differential tester for the GnoVM. It runs the same programs under Go and Gno, and the same realms in one transaction and in many. [About](/r/doppelgopher/doppelgopher:about) has the method and the glossary.
//
// No official runner is set yet.
