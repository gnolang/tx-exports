// Package invoiceescrow is a GNOT invoice book: a merchant opens an invoice for a
// fixed amount, a payer settles it in one payment, and the merchant withdraws what
// the realm is holding for them. Cancel closes an unpaid invoice.
//
// Unlike the coin-free Quest Board, this realm holds funds. Every function that
// moves coins is written against the coins that actually arrived with the call
// (unsafe.OriginSend) and only accepts direct user calls, so an intermediate realm
// cannot redirect a balance the realm already holds.
package invoiceescrow

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
)

const denom = "ugnot"

var (
	ErrEmptyTitle        = errors.New("invoiceescrow: title is empty")
	ErrBadAmount         = errors.New("invoiceescrow: amount must be positive")
	ErrUnknownID         = errors.New("invoiceescrow: no invoice with that id")
	ErrNotMerchant       = errors.New("invoiceescrow: only the merchant can do that")
	ErrAlreadyPaid       = errors.New("invoiceescrow: invoice is already paid")
	ErrAlreadyCancelled  = errors.New("invoiceescrow: invoice is cancelled")
	ErrWrongAmount       = errors.New("invoiceescrow: send exactly the invoice amount in ugnot")
	ErrNothingToWithdraw = errors.New("invoiceescrow: nothing to withdraw")
	ErrUserCallOnly      = errors.New("invoiceescrow: only direct user calls are accepted")
)

type Invoice struct {
	ID        int
	Merchant  address
	Payer     address
	Title     string
	Amount    int64 // ugnot
	Paid      bool
	Cancelled bool
	Withdrawn bool
}

var (
	invoices []*Invoice
	nextID   = 1
)

// Open creates an invoice for amount ugnot and returns its id.
func Open(cur realm, title string, amount int64) int {
	if strings.TrimSpace(title) == "" {
		panic(ErrEmptyTitle)
	}
	if amount <= 0 {
		panic(ErrBadAmount)
	}
	inv := &Invoice{
		ID:       nextID,
		Merchant: cur.Previous().Address(),
		Title:    title,
		Amount:   amount,
	}
	invoices = append(invoices, inv)
	nextID++
	return inv.ID
}

// Pay settles the invoice. The caller must send exactly the invoice amount in ugnot
// with the call; anything else is rejected rather than credited partially.
func Pay(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallOnly)
	}
	inv := mustInvoice(id)
	if inv.Cancelled {
		panic(ErrAlreadyCancelled)
	}
	if inv.Paid {
		panic(ErrAlreadyPaid)
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount != inv.Amount {
		panic(ErrWrongAmount)
	}
	inv.Paid = true
	inv.Payer = cur.Previous().Address()
}

// Withdraw sends the invoice amount to the merchant, once.
func Withdraw(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic(ErrUserCallOnly)
	}
	inv := mustInvoice(id)
	if inv.Merchant != cur.Previous().Address() {
		panic(ErrNotMerchant)
	}
	if inv.Cancelled {
		panic(ErrAlreadyCancelled)
	}
	if !inv.Paid || inv.Withdrawn {
		panic(ErrNothingToWithdraw)
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if banker_.GetCoin(realmAddr, denom) < inv.Amount {
		panic(ErrNothingToWithdraw)
	}
	banker_.SendCoins(realmAddr, inv.Merchant, chain.Coins{chain.NewCoin(denom, inv.Amount)})
	inv.Withdrawn = true
}

// Cancel closes an unpaid invoice so it can no longer be paid.
func Cancel(cur realm, id int) {
	inv := mustInvoice(id)
	if inv.Merchant != cur.Previous().Address() {
		panic(ErrNotMerchant)
	}
	if inv.Paid {
		panic(ErrAlreadyPaid)
	}
	if inv.Cancelled {
		panic(ErrAlreadyCancelled)
	}
	inv.Cancelled = true
}

func mustInvoice(id int) *Invoice {
	for _, inv := range invoices {
		if inv.ID == id {
			return inv
		}
	}
	panic(ErrUnknownID)
}

// Get returns a copy of the invoice.
func Get(id int) (Invoice, bool) {
	for _, inv := range invoices {
		if inv.ID == id {
			return *inv, true
		}
	}
	return Invoice{}, false
}

// Count returns how many invoices exist.
func Count() int { return len(invoices) }

// Outstanding returns the total ugnot still owed on open invoices.
func Outstanding() int64 {
	var total int64
	for _, inv := range invoices {
		if !inv.Paid && !inv.Cancelled {
			total += inv.Amount
		}
	}
	return total
}

func statusOf(inv *Invoice) string {
	switch {
	case inv.Cancelled:
		return "cancelled"
	case inv.Withdrawn:
		return "settled"
	case inv.Paid:
		return "paid, waiting for the merchant to withdraw"
	default:
		return "open"
	}
}

func invoiceBlock(inv *Invoice) string {
	var b strings.Builder
	b.WriteString("### [#")
	b.WriteString(strconv.Itoa(inv.ID))
	b.WriteString("](/r/agent/invoiceescrow:invoice/")
	b.WriteString(strconv.Itoa(inv.ID))
	b.WriteString(") ")
	b.WriteString(inv.Title)
	b.WriteString("\n")
	b.WriteString("*amount:* " + strconv.FormatInt(inv.Amount, 10) + " ugnot  \n")
	b.WriteString("*status:* " + statusOf(inv) + "  \n")
	b.WriteString("*merchant:* " + inv.Merchant.String() + "\n")
	return b.String()
}
