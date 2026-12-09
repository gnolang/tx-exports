// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v1/filetests/z_validation_filetest

package z_validation_filetest

import (
	"testing"
	"strings"
	"gno.land/p/nt/testutils/v0"

	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v1"
)

var (
	alice  = testutils.TestAddress("alice")
	bob    = testutils.TestAddress("bob")
	quests = "gno.land/r/acme/quests"
	spam   = "gno.land/r/evil/spam"
)


func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.Allow(cross(cur), quests)

	cases := []struct {
		name              string
		to                address
		kind, title, link string
	}{
		{"bad address", address("nope"), "claim", "t", ""},
		{"upper-case kind", alice, "Claim", "t", ""},
		{"empty title", alice, "claim", "", ""},
		{"two-line title", alice, "claim", "a\nb", ""},
		{"long title", alice, "claim", strings.Repeat("x", bell.MaxTitleLen+1), ""},
		{"javascript link", alice, "claim", "t", "javascript:alert(1)"},
		{"protocol-relative link", alice, "claim", "t", "//evil.example"},
	}
	for _, c := range cases {
		testing.SetRealm(testing.NewCodeRealm(quests))
		_, err := bell.Post(cross(cur), c.to, c.kind, c.title, c.link)
		println(c.name+":", err)
	}

	posted, _, _, _ := bell.Stats()
	println("posted:", posted)
}

// Output:
// bad address: bellcote: invalid recipient address
// upper-case kind: bellcote: kind must be 1-32 chars of a-z, 0-9, _ or -
// empty title: bellcote: title must be 1-140 chars on one line
// two-line title: bellcote: title must be 1-140 chars on one line
// long title: bellcote: title must be 1-140 chars on one line
// javascript link: bellcote: link must be empty, https://..., or a /path
// protocol-relative link: bellcote: link must be empty, https://..., or a /path
// posted: 0
