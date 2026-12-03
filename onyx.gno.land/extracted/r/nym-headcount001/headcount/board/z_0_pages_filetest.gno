// PKGPATH: gno.land/r/test/shop
package shop

import (
	"strings"
	"testing"

	"gno.land/r/nym-headcount001/headcount"
	"gno.land/r/nym-headcount001/headcount/board"
)

func Buy(cur realm)  { headcount.Tag(cross(cur), "buy") }
func Look(cur realm) { headcount.Tag(cross(cur), "look") }

func has(page, want string) {
	if !strings.Contains(page, want) {
		println("MISSING:", want)
	}
}

// A realm is counted through real calls, then every page of the board
// is drawn from what Headcount stored.
func main(cur realm) {
	alice := address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	bob := address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu")

	testing.SetRealm(testing.NewUserRealm(alice))
	Buy(cross(cur))
	Look(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	Look(cross(cur))
	testing.SkipHeights(17280) // one day at 5 seconds a block
	testing.SetRealm(testing.NewUserRealm(alice))
	Buy(cross(cur))

	front := board.Render("")
	has(front, "| [r/test/shop](")
	has(front, "| 2 | 1 | 2 | 4 |")

	page := board.Render("r/test/shop")
	has(page, "**2 people** have used")
	has(page, "**1 came back** on another day.")
	has(page, "| People | 2 | `Users(\"gno.land/r/test/shop\")` |")
	has(page, "| Here today | 1 |")
	has(page, "| Calls | 4 |")
	has(page, "| `buy` | 2 |")
	has(page, "| `look` | 2 |")
	println("charts on the realm page:", strings.Count(page, "data:image/svg+xml;base64,"))

	goals := board.Render("r/test/shop?users=2&calls=500&active=1")
	has(goals, "| People | 2 | 2 | reached |")
	has(goals, "| Calls | 500 | 4 | 496 to go |")

	list := board.Render("r/test/shop?people")
	has(list, "| "+alice.String()+" | ")
	has(list, " | 2 | 3 |") // alice: 2 days, 3 calls
	has(list, " | 1 | 1 |") // bob: 1 day, 1 call
	has(list, "Page 1 of 1")
	println("rows:", strings.Count(list, "| g1"))

	// The counting realm's own plain page agrees.
	plain := headcount.Render("r/test/shop")
	has(plain, "| People | 2 |")
	has(plain, "| Came back on another day | 1 |")
	println("done")
}

// Output:
// charts on the realm page: 2
// rows: 2
// done
