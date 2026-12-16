// Package office orders coffee by the book. It publishes its terms as a Kini
// article and refuses every order once those terms are no longer true. Nobody
// has to notice the change, and nobody has to update this realm.
package office

import (
	"strconv"

	"gno.land/r/nym-kiniapp001/kini/v2"
)

const maxCups = 20

var (
	terms, rule int // the article and the claim that guard Order
	cups        int
)

// The realm itself is the author of its terms, so no wallet can rewrite them.
func init(cur realm) {
	terms = kini.Publish(cross(cur), "Terms of the office coffee order",
		"The [office](/r/nym-kiniapp001/office/v2) buys its coffee at [Cafe Kini](/r/nym-kiniapp001/cafe/v2), as long as the price stays within the budget below.\n\n"+
			"This page is not only a description. The office realm reads the claim before every order and refuses when it does not hold.")
	rule = kini.AddClaim(cross(cur), terms, "A coffee fits the budget of 28000",
		"gno.land/r/nym-kiniapp001/cafe/v2:coffee-price", "at-most", "28000", 0)
}

// Order adds cups to the office order and returns the new total. This is a
// demo: no coins move.
func Order(cur realm, n int) int {
	if n < 1 || n > maxCups {
		panic("order 1 to " + strconv.Itoa(maxCups) + " cups")
	}
	if status := kini.Status(terms, rule); status != "TRUE" {
		panic("the terms do not hold: " + status)
	}
	cups += n
	return cups
}

// Render shows the order and whether the terms hold right now.
func Render(_ string) string {
	article := "/r/nym-kiniapp001/kini/v2:a/" + strconv.Itoa(terms)
	return "# Office coffee\n\nCups ordered so far: **" + strconv.Itoa(cups) + "**\n\n" +
		"The [terms](" + article + ") are **" + kini.Status(terms, rule) + "**. An order goes through only while they are TRUE.\n\n" +
		"Raise the price in the [cafe](/r/nym-kiniapp001/cafe/v2) to 30000 and try again: the same order is refused.\n\n" +
		"<gno-button href=\"/r/nym-kiniapp001/office/v2$help&func=Order&n=2\" label=\"Order 2 cups\" />\n"
}
