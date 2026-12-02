// Package btcpay lets any realm (or person) take payment in bitcoin.
//
// A merchant opens an invoice: a Bitcoin address it controls, an amount in sats, a memo and how
// many confirmations it wants. btcpay gives the invoice an exact amount of its own (the asked
// amount, or a few sats more if another open invoice to the same address already uses it), so
// one payment can only ever settle one invoice. The payer sends that amount from any wallet
// within PayWindow blocks; anyone then submits the transaction and its Merkle proof with Pay,
// and btcpay checks it against Bitcoin headers verified by the relay realm.
//
// Integrating realms open invoices themselves and gate their action on IsPaid:
//
//	id := btcpay.Open(cross(cur), "tb1q...", 2_000, "name alice", 1) // Merchant() is your realm
//	...
//	if btcpay.IsPaid(id) { /* deliver */ }
//
// Anyone can open an invoice, so an id that comes from a user proves nothing until its Merchant
// (or MerchantPkg), Address and Sats are checked. Opening the invoice from your realm and storing
// the id, as btcnames does, avoids that question.
//
// Off-chain apps can follow invoices through two events, InvoiceOpened and InvoicePaid (see
// Open and Pay), instead of polling Status. Expiry is not a transaction, so it has no event: an
// open invoice is expired once the relay tip passes Deadline + ClaimGrace.
package btcpay

import (
	"chain"
	"chain/runtime/unsafe"
	"encoding/hex"
	"errors"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	btcspv "gno.land/p/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/btcspv/v2"
	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcrelay/v2"
)

const (
	MinSats          = 1_000
	MaxSats          = 2_100_000_000_000_000 // all bitcoin: a sanity bound only
	PayWindow        = 12                    // blocks after opening in which the payment must be mined (~2 h)
	ClaimGrace       = 36                    // blocks after the window during which a mined payment can still be submitted
	MinConfirmations = 1
	MaxConfirmations = 6
	MaxMemo          = 140 // characters
	MaxBump          = 100 // how far above the asked amount an invoice may go to stay unique
)

var (
	ErrAmount        = errors.New("btcpay: amount must be at least 1,000 sats")
	ErrConfirmations = errors.New("btcpay: confirmations must be between 1 and 6")
	ErrMemo          = errors.New("btcpay: memo must be at most 140 characters")
	ErrBusy          = errors.New("btcpay: too many open invoices near that amount to that address")
	ErrNoInvoice     = errors.New("btcpay: no such invoice")
	ErrNotOpen       = errors.New("btcpay: invoice is not waiting for payment")
	ErrWindow        = errors.New("btcpay: payment is outside the invoice's window")
	ErrTxUsed        = errors.New("btcpay: transaction already paid this invoice")
	ErrWrongAmount   = errors.New("btcpay: transaction does not pay the exact amount to the invoice's address")
	ErrNotConfirmed  = errors.New("btcpay: payment is not confirmed by the relay yet")
	ErrNoCoins       = errors.New("btcpay: this call takes no coins")
)

// Invoice is one request for payment.
type Invoice struct {
	ID            uint64
	Merchant      address // who opened it: a realm's address when a realm opened it
	MerchantPkg   string  // that realm's package path ("" when a person opened it)
	Address       string  // where the bitcoin goes
	script        string
	AskedSats     uint64 // what the merchant asked
	Sats          uint64 // exact amount to pay: AskedSats, or a few sats more to keep it unique
	Memo          string
	Confirmations uint64
	After         uint64 // relay tip when opened: the payment must be in a later block
	Deadline      uint64 // last block the payment may be in
	PaidTx        string
	PaidHeight    uint64
}

var (
	invoices  = avl.NewTree() // id -> *Invoice
	pending   = avl.NewTree() // script + amount -> id, for invoices still open
	usedTxs   = avl.NewTree() // txid + id -> true
	count     uint64
	paidCount uint64
)

// Open creates an invoice and returns its id. Read Sats (or Terms) for the exact amount to pay:
// it can be up to MaxBump sats above sats.
func Open(cur realm, btcAddress string, sats uint64, memo string, confirmations uint64) uint64 {
	noCoins()
	if sats < MinSats || sats > MaxSats {
		panic(ErrAmount)
	}
	if confirmations < MinConfirmations || confirmations > MaxConfirmations {
		panic(ErrConfirmations)
	}
	memo = clean(memo)
	if utf8.RuneCountInString(memo) > MaxMemo {
		panic(ErrMemo)
	}
	params := btcspv.Mainnet()
	if btcrelay.Network() == btcspv.Testnet4().Name {
		params = btcspv.Testnet4()
	}
	script, err := btcspv.AddressScript(btcAddress, params)
	if err != nil {
		panic(err)
	}
	tip, _ := btcrelay.Tip()
	amount := freeAmount(string(script), sats, tip)

	caller := cur.Previous()
	count++
	invoices.Set(be(count), &Invoice{
		ID: count, Merchant: caller.Address(), MerchantPkg: caller.PkgPath(),
		Address: btcAddress, script: string(script), AskedSats: sats, Sats: amount, Memo: memo,
		Confirmations: confirmations, After: tip, Deadline: tip + PayWindow,
	})
	pending.Set(string(script)+be(amount), count)
	chain.Emit("InvoiceOpened", "id", u64(count), "merchant", caller.Address().String(),
		"merchant_pkg", caller.PkgPath(), "address", btcAddress, "sats", u64(amount),
		"after", u64(tip), "deadline", u64(tip+PayWindow))
	return count
}

// freeAmount is the first amount from sats up that no open invoice to this script uses.
func freeAmount(script string, sats, tip uint64) uint64 {
	for amount := sats; amount <= sats+MaxBump; amount++ {
		v := pending.Get(script + be(amount))
		if v == nil {
			return amount
		}
		if statusOf(mustGet(v.(uint64)), tip) != "open" {
			pending.Remove(script + be(amount)) // that invoice can no longer be paid
			return amount
		}
	}
	panic(ErrBusy)
}

// Pay settles invoice id with its payment: the raw transaction (witness data allowed), its block
// height and its Merkle proof in mempool.space's format. Anyone may call it.
func Pay(_ realm, id uint64, rawTxHex string, height uint64, proofHex string, index uint32) {
	noCoins()
	inv := mustGet(id)
	if inv.PaidTx != "" {
		panic(ErrNotOpen)
	}
	if height <= inv.After || height > inv.Deadline {
		panic(ErrWindow)
	}
	raw, err := hex.DecodeString(rawTxHex)
	if err != nil {
		panic(err)
	}
	tx, err := btcspv.ParseTx(raw)
	if err != nil {
		panic(err)
	}
	used := string(tx.TxID[:]) + be(id)
	if usedTxs.Has(used) {
		panic(ErrTxUsed)
	}
	if tx.PaidTo([]byte(inv.script)) != inv.Sats {
		panic(ErrWrongAmount)
	}
	if !btcrelay.VerifyTx(tx.TxID.Hex(), height, proofHex, index, inv.Confirmations) {
		panic(ErrNotConfirmed)
	}
	usedTxs.Set(used, true)
	inv.PaidTx = tx.TxID.Hex()
	inv.PaidHeight = height
	paidCount++
	if v := pending.Get(inv.script + be(inv.Sats)); v != nil && v.(uint64) == id {
		pending.Remove(inv.script + be(inv.Sats))
	}
	chain.Emit("InvoicePaid", "id", u64(id), "merchant", inv.Merchant.String(),
		"merchant_pkg", inv.MerchantPkg, "sats", u64(inv.Sats), "tx", inv.PaidTx, "height", u64(height))
}

// IsPaid reports whether invoice id was paid. Check who opened it (Terms) if the id came from a user.
func IsPaid(id uint64) bool {
	v := invoices.Get(be(id))
	return v != nil && v.(*Invoice).PaidTx != ""
}

// Status is "paid", "open" (still payable) or "expired" (window and grace over, unpaid).
func Status(id uint64) string {
	tip, _ := btcrelay.Tip()
	return statusOf(mustGet(id), tip)
}

// Terms returns who opened the invoice, where to pay, the exact amount, and the paying
// transaction ("" while unpaid). The same shape as btcinvoice's Terms.
func Terms(id uint64) (merchant address, btcAddress string, sats uint64, paidTx string) {
	inv := mustGet(id)
	return inv.Merchant, inv.Address, inv.Sats, inv.PaidTx
}

// Get returns a copy of the invoice.
func Get(id uint64) Invoice { return *mustGet(id) }

// Stats returns how many invoices were opened and how many were paid.
func Stats() (opened, paid uint64) { return count, paidCount }

// InvoiceJSON returns one invoice as JSON ("null" if there is no such invoice).
func InvoiceJSON(id uint64) string {
	v := invoices.Get(be(id))
	if v == nil {
		return "null"
	}
	tip, _ := btcrelay.Tip()
	inv := v.(*Invoice)
	return invoiceJSON(inv, statusOf(inv, tip))
}

// InvoicesJSON returns up to max invoices, newest first; status is "open", "paid", "expired" or "" for all.
func InvoicesJSON(status string, max int) string {
	if max <= 0 || max > 100 {
		max = 100
	}
	tip, _ := btcrelay.Tip()
	parts := []string{}
	invoices.ReverseIterate("", "", func(_ string, v any) bool {
		inv := v.(*Invoice)
		if s := statusOf(inv, tip); status == "" || s == status {
			parts = append(parts, invoiceJSON(inv, s))
		}
		return len(parts) >= max
	})
	return "[" + strings.Join(parts, ",") + "]"
}

// ConfigJSON describes btcpay's rules for clients.
func ConfigJSON() string {
	tip, _ := btcrelay.Tip()
	return `{"network":"` + btcrelay.Network() + `","relay_tip":` + u64(tip) + `,"min_sats":` + u64(MinSats) +
		`,"pay_window":` + u64(PayWindow) + `,"claim_grace":` + u64(ClaimGrace) +
		`,"min_confirmations":` + u64(MinConfirmations) + `,"max_confirmations":` + u64(MaxConfirmations) +
		`,"invoices":` + u64(count) + `,"paid":` + u64(paidCount) + `}`
}

func statusOf(inv *Invoice, tip uint64) string {
	switch {
	case inv.PaidTx != "":
		return "paid"
	case tip > inv.Deadline+ClaimGrace:
		return "expired"
	default:
		return "open"
	}
}

func invoiceJSON(inv *Invoice, status string) string {
	return `{"id":` + u64(inv.ID) + `,"merchant":"` + inv.Merchant.String() + `","merchant_pkg":` + jsonString(inv.MerchantPkg) +
		`,"address":"` + inv.Address + `","asked_sats":` + u64(inv.AskedSats) + `,"sats":` + u64(inv.Sats) +
		`,"memo":` + jsonString(inv.Memo) + `,"confirmations":` + u64(inv.Confirmations) +
		`,"after":` + u64(inv.After) + `,"deadline":` + u64(inv.Deadline) + `,"status":"` + status +
		`","paid_tx":"` + inv.PaidTx + `","paid_height":` + u64(inv.PaidHeight) + `}`
}

func mustGet(id uint64) *Invoice {
	v := invoices.Get(be(id))
	if v == nil {
		panic(ErrNoInvoice)
	}
	return v.(*Invoice)
}

func noCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic(ErrNoCoins)
	}
}

// clean trims a memo and keeps it on one line.
func clean(s string) string {
	var b strings.Builder
	for _, r := range strings.TrimSpace(s) {
		switch {
		case r == '\n' || r == '\r' || r == '\t':
			b.WriteRune(' ')
		case r < 0x20 || r == 0x7f || r == utf8.RuneError:
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

func jsonString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch r {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func be(v uint64) string {
	b := make([]byte, 8)
	for i := 7; i >= 0; i-- {
		b[i] = byte(v)
		v >>= 8
	}
	return string(b)
}

func u64(v uint64) string {
	if v == 0 {
		return "0"
	}
	var b [20]byte
	i := len(b)
	for v > 0 {
		i--
		b[i] = byte('0' + v%10)
		v /= 10
	}
	return string(b[i:])
}
