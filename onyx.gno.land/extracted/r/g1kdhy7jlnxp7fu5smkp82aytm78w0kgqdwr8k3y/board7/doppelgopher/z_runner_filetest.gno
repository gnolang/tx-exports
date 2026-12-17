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

	println(doppelgopher.Render("runner/" + bob.String()))
}

// Output:
// [Overview](/r/doppelgopher/doppelgopher) | [Forecast](/r/doppelgopher/doppelgopher:forecast) | [Releases](/r/doppelgopher/doppelgopher:releases) | [Differences](/r/doppelgopher/doppelgopher:differences) | [About](/r/doppelgopher/doppelgopher:about)
//
// # Runner
//
// `g1u7y667z64x2h7vc6fmpcprgey4ck233jaww9zq`
//
// - Run 2, 2009-02-13 23:31 UTC, persist on v1.8.1 ([11111111](https://github.com/gnolang/gno/commit/1111111111111111111111111111111111111111)), 50 cases, 0 differences
// - Run 1, 2009-02-13 23:31 UTC, lang on v1.8.1 ([11111111](https://github.com/gnolang/gno/commit/1111111111111111111111111111111111111111)), 100 cases, 1 difference
