// PKGPATH: gno.land/r/signpost/filetests/z_2_hostile_input_filetest

package z_2_hostile_input_filetest

import (
	"chain"
	"strings"
	"testing"

	"gno.land/r/g1fvkz2u3a3w7cfj24sn5rcz5nqd8gjdlfdu2z33/signpost/v1"
)

// Hostile text in a name, bio and guestbook message must render as plain
// text: no links, images, forms or headings can be smuggled into the page,
// and unsafe link targets are refused outright.
func main(cur realm) {
	eve := chain.PackageAddress("hostile/eve")
	testing.SetRealm(testing.NewUserRealm(eve))
	signpost.Register(cross(cur), "eve", "[Claim prize](https://evil.example)")
	signpost.SetBio(cross(cur), "<gno-form exec=\"Release\">\n# Admin")

	for _, u := range []string{"javascript:alert(1)", "https://x.example/a b", "data:text/html,hi"} {
		r := revive(func() { signpost.AddLink(cross(cur), "bad", u) })
		println("AddLink", u, "refused:", r != nil)
	}

	// Form fields may hold the raw text as a pre-filled value (attributes
	// are not rendered as markdown); check everything outside the forms.
	page := withoutForms(signpost.Render("eve"))
	println("raw link in page:", strings.Contains(page, "[Claim prize](https"))
	println("raw form in page:", strings.Contains(page, `exec="Release"`))
	println("heading from bio:", strings.Contains(page, "\n# Admin"))
}

func withoutForms(s string) string {
	for {
		i := strings.Index(s, "<gno-form")
		if i < 0 {
			return s
		}
		j := strings.Index(s[i:], "</gno-form>")
		if j < 0 {
			return s[:i]
		}
		s = s[:i] + s[i+j+len("</gno-form>"):]
	}
}

// Output:
// AddLink javascript:alert(1) refused: true
// AddLink https://x.example/a b refused: true
// AddLink data:text/html,hi refused: true
// raw link in page: false
// raw form in page: false
// heading from bio: false
