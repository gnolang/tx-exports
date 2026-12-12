// Package shop is a small example of a realm that uses Stampback's Notify
// hook. Order records an order and leaves the buyer a postcard whose sender
// is this realm. It sells nothing and holds no coins: it exists to show the
// integration and to give Notify a live caller.
package shop

import (
	"strconv"
	"strings"
	"unicode/utf8"

	stampback "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"
)

const inboxPath = "/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1:to/"

var orders uint64

// Order takes an order for `item` from the calling account and leaves that
// account a postcard about it. The buyer signs the transaction, so the
// buyer pays the postcard's storage deposit, and gets it back on pickup.
func Order(cur realm, item string) uint64 {
	buyer := directCaller("Order", cur)
	if len(item) == 0 || len(item) > 64 || !utf8.ValidString(item) || strings.TrimSpace(item) == "" {
		panic("shop: the item must be 1 to 64 bytes of text")
	}
	orders++
	note := "Order " + strconv.FormatUint(orders, 10) + " received: " + item + ". It ships within 3 days."
	return stampback.Notify(cross(cur), buyer, note, 72)
}

// directCaller returns the account that called fn straight from a
// transaction; rlm must be fn's live realm value. (A realm argument may
// not come first outside a crossing function, hence fn.)
func directCaller(fn string, rlm realm) address {
	if !rlm.IsCurrent() {
		panic("shop: stale realm value")
	}
	prev := rlm.Previous()
	if !prev.IsUserCall() {
		panic("shop: " + fn + " must be called directly by an account")
	}
	return prev.Address()
}

func Render(_ string) string {
	return "# Shop\n\n" +
		"An example realm built on [Stampback](/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1:hook). " +
		"Ordering leaves you a postcard from this realm. You sign the order, so you pay the postcard's storage deposit, " +
		"and you get it back when you pick the postcard up.\n\n" +
		"Orders taken: " + strconv.FormatUint(orders, 10) + "\n\n" +
		"<gno-form exec=\"Order\">\n  <gno-input name=\"item\" placeholder=\"what to order, e.g. a mug\" />\n</gno-form>\n\n" +
		"Then open your inbox: `" + inboxPath + "<your address>`.\n"
}
