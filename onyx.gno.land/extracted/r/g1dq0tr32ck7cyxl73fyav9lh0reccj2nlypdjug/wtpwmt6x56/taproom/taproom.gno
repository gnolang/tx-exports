// Package taproom is a Who Goes There sample realm: a tavern with a landlord,
// a barkeep and a pint price.
package taproom

import (
	"strconv"
)

var (
	admin   = address("g1dq0tr32ck7cyxl73fyav9lh0reccj2nlypdjug")
	barkeep address
	price   int64 = 5
)

// SetBarkeep names who runs the bar.
func SetBarkeep(cur realm, a address) {
	p := cur.Previous()
	if p.IsUserCall() && p.Address() != admin {
		panic("only the landlord names the barkeep")
	}
	barkeep = a
}

// SetPrice sets the price of a pint.
func SetPrice(cur realm, n int64) {
	mustBeCaller(admin, cur)
	if n <= 0 {
		panic("price must be positive")
	}
	price = n
}

func Render(_ string) string {
	return "# Taproom\n\nadmin: " + string(admin) + "\n\nbarkeep: " + string(barkeep) + "\n\nprice: " + strconv.FormatInt(price, 10) + "\n"
}

// mustBeCaller is p/whogoes.MustBeCaller, kept in this realm: Onyx's package
// approver parks p/ packages whose functions take a realm value, so on Onyx the
// guard ships inside each realm that uses it. Same checks, same panic texts.
func mustBeCaller(want address, rlm realm) {
	if !rlm.IsCurrent() {
		panic("whogoes: refused: stale realm value")
	}
	if rlm.Previous().Address() != want {
		panic("whogoes: refused: not the caller")
	}
}
