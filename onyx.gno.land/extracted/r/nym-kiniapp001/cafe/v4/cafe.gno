// Package cafe is a tiny shop that shows Kini at work. Change the price here and
// every article that mentions it changes status in the same transaction.
package cafe

import (
	"strconv"

	"gno.land/r/nym-kiniapp001/kini/v4"
)

const maxPrice = 1000000

var price = 25000

// SetPrice changes the price of a coffee. Anyone may call it: this is a demo.
func SetPrice(cur realm, newPrice int) {
	if newPrice < 1 || newPrice > maxPrice {
		panic("the price must be between 1 and " + strconv.Itoa(maxPrice))
	}
	price = newPrice
	kini.Record(cross(cur), "coffee-price", strconv.Itoa(price))
}

// Render shows the menu.
func Render(_ string) string {
	self := "/r/nym-kiniapp001/cafe/v4"
	return "# Cafe Kini\n\nA coffee costs **" + strconv.Itoa(price) + "**.\n\n" +
		"Anyone can change the price. Then look at the [articles on Kini](/r/nym-kiniapp001/kini/v4) that mention it.\n\n" +
		"<gno-button href=\"" + self + "$help&func=SetPrice&newPrice=30000\" label=\"Raise it to 30000\" variant=\"caution\" />\n" +
		"<gno-button href=\"" + self + "$help&func=SetPrice&newPrice=25000\" label=\"Put it back to 25000\" variant=\"success\" />\n"
}
