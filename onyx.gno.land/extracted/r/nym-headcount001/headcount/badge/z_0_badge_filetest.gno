// PKGPATH: gno.land/r/test/dice
package dice

import (
	"encoding/base64"
	"strings"
	"testing"

	"gno.land/r/nym-headcount001/headcount"
	"gno.land/r/nym-headcount001/headcount/badge"
)

func Roll(cur realm) { headcount.Tag(cross(cur), "roll") }

// The realm shows its own badge, as the docs say to.
func Render(path string) string {
	return "# Dice\n\n" + badge.For("gno.land/r/test/dice") + "\n"
}

func has(page, want string) {
	if !strings.Contains(page, want) {
		println("MISSING:", want)
	}
}

// svgOf decodes the first picture in a page.
func svgOf(page string) string {
	const pre = "data:image/svg+xml;base64,"
	i := strings.Index(page, pre)
	if i < 0 {
		return ""
	}
	rest := page[i+len(pre):]
	raw, err := base64.StdEncoding.DecodeString(rest[:strings.IndexByte(rest, ')')])
	if err != nil {
		panic(err)
	}
	return string(raw)
}

// A realm is counted through real calls: alice on two days, bob on one.
// Its own page then shows a badge drawn from what Headcount stored.
func main(cur realm) {
	alice := address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	bob := address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu")

	testing.SetRealm(testing.NewUserRealm(alice))
	Roll(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	Roll(cross(cur))
	testing.SkipHeights(17280) // one day at 5 seconds a block
	testing.SetRealm(testing.NewUserRealm(alice))
	Roll(cross(cur))

	page := Render("")
	has(page, "[![Headcount: 2 people have used this realm, 1 came back on another day](data:image/svg+xml;base64,")
	has(page, "](/r/nym-headcount001/headcount/board:r/test/dice)")
	svg := svgOf(page)
	has(svg, "2 people · 1 came back")
	println("red dots:", strings.Count(svg, `fill="#e5484d"`), "rings:", strings.Count(svg, `fill="none"`))

	// The badge realm's own page shows the same badge and the line to copy.
	own := badge.Render("r/test/dice")
	has(own, "# Badge for r/test/dice")
	has(own, "2 people have used this realm, 1 came back")
	has(own, `badge.For("gno.land/r/test/dice")`)
	println("done")
}

// Output:
// red dots: 1 rings: 1
// done
