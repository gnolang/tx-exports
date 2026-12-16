// Package btcpay lets any realm (or person) take payment in bitcoin.
//
// A merchant opens an invoice: a Bitcoin address it controls, an amount in sats, a memo and how
// many confirmations it wants. btcpay gives the invoice an exact amount of its own (the asked
// amount, or a few sats more if another open invoice to the same address already uses it), so
// one payment can only ever settle one invoice. The payer sends that amount from any wallet
// within the invoice's window, about PayWindow blocks (of work: see window.gno); anyone then
// submits the transaction and its Merkle proof with Pay, and btcpay checks it against Bitcoin
// headers verified by the relay realm.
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
// open invoice is expired once its Window + ClaimGrace blocks of work have been mined since it
// opened (BlocksLeft and the JSON say where it stands).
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
	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcrelay"
)

const (
	MinSats          = 1_000
	MaxSats          = 2_100_000_000_000_000 // all bitcoin: a sanity bound only
	MaxInvoiceSats   = 10_000                // most an invoice may ask for in real bitcoin (maxInvoice)
	PayWindow        = 12                    // blocks of work after opening in which the payment must be mined (~2 h)
	ClaimGrace       = 36                    // blocks of work after the window during which a mined payment can still be submitted
	MinConfirmations = 1
	MaxConfirmations = 6
	MaxMemo          = 140 // characters
	MaxBump          = 100 // how far above the asked amount an invoice may go to stay unique
)

var (
	ErrAmount        = errors.New("btcpay: amount must be at least 1,000 sats, and at most 10,000 in real bitcoin")
	ErrRelayStale    = errors.New("btcpay: the Bitcoin relay is behind; try again once it has caught up")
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
	Window        uint64 // blocks of work after After in which the payment must be mined (PayWindow, plus the relay's lag)
	afterHash     string // that block's hash, where the payment window starts (window.gno)
	PaidTx        string
	PaidHeight    uint64
}

var (
	invoices  = avl.NewTree() // id -> *Invoice
	pending   = avl.NewTree() // merchant + script + amount -> id, for invoices still open (slotKey)
	usedTxs   = avl.NewTree() // txid + merchant + script -> invoice id (one payment settles one invoice of a merchant's address)
	count     uint64
	paidCount uint64
)

// Open creates an invoice and returns its id. Read Sats (or Terms) for the exact amount to pay:
// it can be up to MaxBump sats above sats, so that none of the caller's open invoices to that
// address share an amount.
func Open(cur realm, btcAddress string, sats uint64, memo string, confirmations uint64) uint64 {
	noCoins()
	if sats < MinSats || sats > maxInvoice() {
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
	window, ok := windowFor(PayWindow)
	if !ok {
		panic(ErrRelayStale)
	}
	tip, tipHash := btcrelay.Tip()
	caller := cur.Previous()
	amount := freeAmount(caller.Address(), string(script), sats)

	count++
	invoices.Set(be(count), &Invoice{
		ID: count, Merchant: caller.Address(), MerchantPkg: caller.PkgPath(),
		Address: btcAddress, script: string(script), AskedSats: sats, Sats: amount, Memo: memo,
		Confirmations: confirmations, After: tip, Window: window, afterHash: tipHash,
	})
	pending.Set(slotKey(caller.Address(), string(script), amount), count)
	chain.Emit("InvoiceOpened", "id", u64(count), "merchant", caller.Address().String(),
		"merchant_pkg", caller.PkgPath(), "address", btcAddress, "sats", u64(amount),
		"after", u64(tip), "pay_window", u64(window))
	return count
}

// maxInvoice is the most an invoice may ask for. A proof here is as strong as the blocks on top of
// the payment, and one forged block could pay every open invoice at once, so real bitcoin is capped
// far below what forging a block costs. Test coins need no cap.
func maxInvoice() uint64 {
	if realBitcoin() {
		return MaxInvoiceSats
	}
	return MaxSats
}

func realBitcoin() bool { return btcrelay.Network() == btcspv.Mainnet().Name }

// freeAmount is the first amount from sats up that none of this merchant's open invoices to this
// script uses.
//
// Amounts are unique per merchant, not globally: anyone can open an invoice to any address, so
// global slots would let a stranger fill all MaxBump+1 amounts of a merchant's address and block
// its checkout. Two merchants' invoices to one address may share an amount, and one payment then
// settles both; that only ever affects a merchant who uses an address it doesn't control, since
// every payment that settles an invoice really paid that invoice's address its exact amount.
func freeAmount(merchant address, script string, sats uint64) uint64 {
	for amount := sats; amount <= sats+MaxBump; amount++ {
		key := slotKey(merchant, script, amount)
		v := pending.Get(key)
		if v == nil {
			return amount
		}
		if statusOf(mustGet(v.(uint64))) != "open" {
			pending.Remove(key) // that invoice can no longer be paid
			return amount
		}
	}
	panic(ErrBusy)
}

func slotKey(merchant address, script string, amount uint64) string {
	return merchant.String() + "|" + script + be(amount)
}

// paidTo sums the outputs paying script, like btcspv's Tx.PaidTo, but treats a value above all
// bitcoin, or a sum that would overflow, as paying nothing. A valid Bitcoin transaction never has
// either; one in a block the relay accepted could only if that block carried real work.
func paidTo(tx btcspv.Tx, script []byte) uint64 {
	var total uint64
	for _, o := range tx.Outputs {
		if string(o.Script) != string(script) {
			continue
		}
		if o.Value > MaxSats || total+o.Value < total || total+o.Value > MaxSats {
			return 0
		}
		total += o.Value
	}
	return total
}

// Pay settles invoice id with its payment: the raw transaction (witness data allowed), its block
// height and its Merkle proof in mempool.space's format. Anyone may call it.
func Pay(_ realm, id uint64, rawTxHex string, height uint64, proofHex string, index uint32) {
	noCoins()
	inv := mustGet(id)
	if inv.PaidTx != "" {
		panic(ErrNotOpen)
	}
	if height <= inv.After || statusOf(inv) == "expired" {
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
	// Keyed by merchant and address, not by invoice: a reorg that re-mines a payment in a later
	// block must not let it settle a second invoice of the same merchant to the same address.
	used := string(tx.TxID[:]) + slotKey(inv.Merchant, inv.script, 0)
	if usedTxs.Has(used) {
		panic(ErrTxUsed)
	}
	if paidTo(tx, []byte(inv.script)) != inv.Sats {
		panic(ErrWrongAmount)
	}
	if ok, late := checkPaid(tx.TxID.Hex(), height, proofHex, index, inv.After, inv.afterHash, inv.Window, inv.Confirmations); !ok {
		if late {
			panic(ErrWindow)
		}
		panic(ErrNotConfirmed)
	}
	usedTxs.Set(used, id)
	inv.PaidTx = tx.TxID.Hex()
	inv.PaidHeight = height
	paidCount++
	if key := slotKey(inv.Merchant, inv.script, inv.Sats); pending.Has(key) && pending.Get(key).(uint64) == id {
		pending.Remove(key)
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
	return statusOf(mustGet(id))
}

// BlocksLeft returns about how many Bitcoin blocks remain for paying invoice id (0 once its window
// has passed). They are blocks of work: minimum-difficulty blocks don't count (window.gno).
func BlocksLeft(id uint64) uint64 {
	inv := mustGet(id)
	return blocksLeft(inv.After, inv.afterHash, inv.Window)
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
	inv := v.(*Invoice)
	return invoiceJSON(inv, statusOf(inv))
}

// InvoicesJSON returns up to max invoices, newest first; status is "open", "paid", "expired" or "" for all.
func InvoicesJSON(status string, max int) string {
	if max <= 0 || max > 100 {
		max = 100
	}
	parts := []string{}
	invoices.ReverseIterate("", "", func(_ string, v any) bool {
		inv := v.(*Invoice)
		if s := statusOf(inv); status == "" || s == status {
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
		`,"max_sats":` + u64(maxInvoice()) + `,"pay_window":` + u64(PayWindow) + `,"claim_grace":` + u64(ClaimGrace) +
		`,"min_confirmations":` + u64(MinConfirmations) + `,"max_confirmations":` + u64(MaxConfirmations) +
		`,"invoices":` + u64(count) + `,"paid":` + u64(paidCount) + `}`
}

func statusOf(inv *Invoice) string {
	switch {
	case inv.PaidTx != "":
		return "paid"
	case used(inv.After, inv.afterHash) > inv.Window+ClaimGrace:
		return "expired"
	default:
		return "open"
	}
}

// deadline estimates the last block the payment may be in: the relay tip plus the blocks of work
// left. Minimum-difficulty blocks push it further out as they arrive.
func deadline(inv *Invoice, status string) (estimate, left uint64) {
	if status != "open" {
		return inv.After + inv.Window, 0
	}
	tip, _ := btcrelay.Tip()
	left = blocksLeft(inv.After, inv.afterHash, inv.Window)
	return tip + left, left
}

func invoiceJSON(inv *Invoice, status string) string {
	est, left := deadline(inv, status)
	return `{"id":` + u64(inv.ID) + `,"merchant":"` + inv.Merchant.String() + `","merchant_pkg":` + jsonString(inv.MerchantPkg) +
		`,"address":"` + inv.Address + `","asked_sats":` + u64(inv.AskedSats) + `,"sats":` + u64(inv.Sats) +
		`,"memo":` + jsonString(inv.Memo) + `,"confirmations":` + u64(inv.Confirmations) +
		`,"after":` + u64(inv.After) + `,"window":` + u64(inv.Window) + `,"deadline":` + u64(est) + `,"blocks_left":` + u64(left) + `,"status":"` + status +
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
