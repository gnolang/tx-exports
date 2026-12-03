// PKGPATH: gno.land/r/test
package test

import (
	"strings"

	brewery "gno.land/r/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/brewery/v1"
)

// A visitor-chosen path must not come back as live markdown: otherwise a
// crafted gnoweb URL shows a link or image under the realm's own name.
func main() {
	for _, p := range []string{
		"[Claim your free GNOT](https://evil.example/drain)",
		"brew/![x](https://evil.example/pixel.png)",
	} {
		println(strings.Contains(brewery.Render(p), "evil.example"))
	}
}

// Output:
// false
// false
