// PKGPATH: gno.land/r/signpost/filetests/z_0_journey_filetest

package z_0_journey_filetest

import (
	"chain"
	"testing"

	"gno.land/r/g1fvkz2u3a3w7cfj24sn5rcz5nqd8gjdlfdu2z33/signpost/v1"
)

// One page's life: Ada claims a handle and sets up her page, then Bob
// visits, cheers and signs the guestbook. (Tips need a real wallet call,
// which a filetest cannot make; they are covered by TestTip.)
func main(cur realm) {
	ada := chain.PackageAddress("journey/ada")
	bob := chain.PackageAddress("journey/bob")

	testing.SetRealm(testing.NewUserRealm(ada))
	signpost.Register(cross(cur), "ada", "Ada Lovelace")
	signpost.SetBio(cross(cur), "First programmer.")
	signpost.SetTheme(cross(cur), "midnight")
	signpost.AddLink(cross(cur), "Notes", "https://example.com/notes")
	signpost.AddLink(cross(cur), "My realm", "/r/ada/home")

	testing.SetRealm(testing.NewUserRealm(bob))
	signpost.Cheer(cross(cur), "ada")
	signpost.Sign(cross(cur), "ada", "Lovely engine!")

	p, _ := signpost.ProfileOf("ada")
	println("handle:", p.Handle, "| name:", p.Name, "| theme:", p.Theme)
	println("links:", len(p.Links), "| first:", p.Links[0].Label, p.Links[0].URL)
	println("cheers:", p.Cheers, "| signatures:", p.Signatures)
	println("bob cheered:", signpost.HasCheered("ada", bob))
	println("name service:", signpost.HandleOf(ada), "/", signpost.DisplayName(ada))
}

// Output:
// handle: ada | name: Ada Lovelace | theme: midnight
// links: 2 | first: Notes https://example.com/notes
// cheers: 1 | signatures: 1
// bob cheered: true
// name service: ada / @ada
