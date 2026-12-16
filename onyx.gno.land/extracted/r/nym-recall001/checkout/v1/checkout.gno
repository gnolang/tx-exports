// Package checkout is a small example of a realm that protects itself with
// Recall. It takes orders and works out a fee with a published fee library.
//
// When the publisher of that library recalls it, this realm stops taking
// orders without anyone having to touch it. Cancelling an order keeps working,
// because a guard belongs on the way in and never on the way out.
//
// It keeps a record of orders only. No coins are involved.
package checkout

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-recall001/feemath/v1"
	"gno.land/p/nym-recall001/notice/v1"
	"gno.land/r/nym-recall001/recall/v1"
)

const (
	// dependency is the path guarded below: the fee library imported above.
	dependency = "gno.land/p/nym-recall001/feemath/v1"
	feeBps     = 250 // 2.5%
	maxAmount  = 1_000_000_000_000
)

type order struct {
	buyer     address
	amount    int64
	fee       int64
	cancelled bool
}

var orders = avl.NewTree() // id -> *order

// PlaceOrder records an order and returns its id. It stops if the fee library
// has been recalled.
func PlaceOrder(cur realm, amount int64) string {
	recall.Guard(dependency)
	if amount <= 0 || amount > maxAmount {
		panic("checkout: amount must be between 1 and " + strconv.Itoa(maxAmount))
	}
	id := strconv.Itoa(orders.Size() + 1)
	orders.Set(id, &order{
		buyer:  cur.Previous().Address(),
		amount: amount,
		fee:    feemath.Fee(amount, feeBps),
	})
	return id
}

// CancelOrder cancels the caller's own order. It is deliberately not guarded.
func CancelOrder(cur realm, id string) {
	o, _ := orders.Get(id).(*order)
	if o == nil {
		panic("checkout: no such order")
	}
	if o.buyer != cur.Previous().Address() {
		panic("checkout: not your order")
	}
	if o.cancelled {
		panic("checkout: already cancelled")
	}
	o.cancelled = true
}

// Render shows whether the shop is open and the latest orders.
func Render(string) string {
	out := "# Checkout\n\nAn example realm guarded by [Recall](/r/nym-recall001/recall/v1).\n\n"
	level := recall.Get(dependency).Level
	link := "[" + dependency + "](/r/nym-recall001/recall/v1:" + dependency + ")"
	if level == notice.Recalled {
		out += "**Closed to new orders.** Its fee library " + link + " has been recalled. Existing orders can still be cancelled.\n\n"
	} else {
		out += "**Open.** Its fee library " + link + " is " + level.String() + ".\n\n"
	}
	out += "## Latest orders\n\n"
	if orders.Size() == 0 {
		return out + "None yet.\n"
	}
	out += "| Order | Amount | Fee | State |\n|---|---|---|---|\n"
	for n := orders.Size(); n > 0 && n > orders.Size()-10; n-- {
		id := strconv.Itoa(n)
		o := orders.Get(id).(*order)
		state := "placed"
		if o.cancelled {
			state = "cancelled"
		}
		out += "| " + id + " | " + strconv.FormatInt(o.amount, 10) + " | " + strconv.FormatInt(o.fee, 10) + " | " + state + " |\n"
	}
	return out
}
