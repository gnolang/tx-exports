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
// # Doppelgopher scoreboard
//
// Doppelgopher is a differential tester for the GnoVM. It checks that Gno does what Go and its own rules say, and reports every difference it finds. Its source and method are at [github.com/Aureliolo/doppelgopher](https://github.com/Aureliolo/doppelgopher).
//
// ## What it checks
//
// - **lang** runs random programs that are valid in both languages under real Go and under Gno. Any difference in output, panic or exit is a finding.
// - **persist** runs random realms with tangled state as one transaction, as one transaction per operation and as one crossing call. Any difference in state, panic or error is a finding.
//
// ## How to read the numbers
//
// - **Cases** is how many generated programs or realms ran. Most match, and the rest land in buckets.
// - **Buckets** group differing cases by cause. A bucket's number is how many cases landed in it.
// - **New** is a difference on no list yet.
// - **Found by Doppelgopher** is a difference whose GitHub issue was filed from this tool's own findings.
// - **Known** is a difference that already has an issue filed by someone else.
// - **Intended** is a difference Gno documents as deliberate, with a link to the compatibility doc.
// - **Uncatalogued** is a bucket the catalogue has no entry for yet.
// - The **catalogue owner** is the address that deployed this realm. Only it writes bucket titles, verdicts and examples.
// - The **official runner** is the one address whose runs fill these tables and charts. Runs from other addresses show on their own runner page only.
//
// ## Latest results
//
// No official runner is set yet.
//
// ## Who runs this
//
// - Catalogue owner:
