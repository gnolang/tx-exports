// Package tablink is TabLink: shareable invoice tabs with on-chain escrow
// for Gno.land, built for the Gnome Tavern Hackathon.
//
// A seller creates an invoice (item, amount in ugnot, expiry, optional
// designated buyer) and shares its link. Anyone (or only the designated
// buyer) can pay it in one or several instalments; every payment is held
// in escrow by this realm. The invoice flips to PAID only when the full
// amount has actually arrived — never on a promise. The seller then
// releases the escrowed funds. If the invoice expires before it is fully
// paid, each payer can claim their own contribution back. Overpayment,
// payment after expiry, double release and double refund all abort.
//
// Amounts are in ugnot (1 GNOT = 1,000,000 ugnot). Testnet only for the
// hackathon demo; no real funds should ever be sent to this realm.
package tablink

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// Denom is the only coin this realm accepts.
const Denom = "ugnot"

// Invoice statuses.
const (
	StatusOpen      = "OPEN"
	StatusPaid      = "PAID"
	StatusReleased  = "RELEASED"
	StatusCancelled = "CANCELLED"
	StatusRefunded  = "REFUNDED"
)

const (
	maxItemLen    = 120
	maxAmount     = 1000000000000 // 1,000,000 GNOT sanity cap
	minExpirySecs = 60
	maxExpirySecs = 30 * 24 * 3600
)

// Invoice is one payment tab.
type Invoice struct {
	ID        int
	Seller    address
	Buyer     string // designated payer address, "" = anyone may pay
	Item      string
	Amount    int64 // ugnot due
	Paid      int64 // ugnot received into escrow
	Refunded  int64 // ugnot returned to payers after expiry
	Status    string
	CreatedAt int64 // unix seconds
	ExpiresAt int64 // unix seconds
	PaidAt    int64 // unix seconds, 0 until fully paid
	Payers    int   // distinct payer count
}

var (
	invoices      = map[int]*Invoice{}
	contributions = map[string]int64{} // "<id>:<payer>" -> ugnot still escrowed
	nextID        = 1
	escrowTotal   int64 // ugnot currently held for OPEN/PAID invoices
	paidCount     int
	releasedTotal int64
	refundedTotal int64
)

func require(cond bool, msg string) {
	if !cond {
		panic("tablink: " + msg)
	}
}

func mustGet(id int) *Invoice {
	inv, ok := invoices[id]
	require(ok, "invoice not found")
	return inv
}

func contributionKey(id int, payer address) string {
	return strconv.Itoa(id) + ":" + string(payer)
}

// CreateInvoice opens a new tab. The caller is the seller. buyer may be ""
// (anyone can pay) or a g1... address (only that payer may pay). No coins
// may be attached. Returns the invoice id — share Render("invoice/<id>").
func CreateInvoice(cur realm, item string, amount int64, expirySeconds int64, buyer string) int {
	require(cur.Previous().IsUserCall(), "only direct user calls")
	require(len(unsafe.OriginSend()) == 0, "do not attach coins when creating an invoice")
	item = strings.TrimSpace(item)
	require(item != "", "item is required")
	require(len(item) <= maxItemLen, "item too long")
	require(amount > 0 && amount <= maxAmount, "amount out of range")
	require(expirySeconds >= minExpirySecs && expirySeconds <= maxExpirySecs, "expiry out of range (60s..30d)")
	buyer = strings.TrimSpace(buyer)
	if buyer != "" {
		require(len(buyer) == 40 && strings.HasPrefix(buyer, "g1"), "buyer must be a g1 address or empty")
		require(buyer != string(cur.Previous().Address()), "seller cannot be the designated buyer")
	}
	now := time.Now().Unix()
	inv := &Invoice{
		ID:        nextID,
		Seller:    cur.Previous().Address(),
		Buyer:     buyer,
		Item:      item,
		Amount:    amount,
		Status:    StatusOpen,
		CreatedAt: now,
		ExpiresAt: now + expirySeconds,
	}
	invoices[nextID] = inv
	nextID++
	return inv.ID
}

// Pay pays (part of) an invoice. Attach ugnot with -send; partial payments
// accumulate in escrow. Overpaying the remaining balance aborts, so a tab
// can never collect more than its amount. Returns total paid so far.
func Pay(cur realm, id int) int64 {
	require(cur.Previous().IsUserCall(), "only direct user calls")
	inv := mustGet(id)
	require(inv.Status == StatusOpen, "invoice is not open for payment")
	require(time.Now().Unix() < inv.ExpiresAt, "invoice expired")
	payer := cur.Previous().Address()
	require(payer != inv.Seller, "seller cannot pay their own invoice")
	if inv.Buyer != "" {
		require(string(payer) == inv.Buyer, "this invoice is reserved for a designated buyer")
	}
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == Denom && sent[0].Amount > 0, "attach a positive ugnot amount with -send")
	remaining := inv.Amount - inv.Paid
	require(sent[0].Amount <= remaining, "overpayment: exceeds remaining balance")

	key := contributionKey(id, payer)
	if contributions[key] == 0 {
		inv.Payers++
	}
	contributions[key] += sent[0].Amount
	inv.Paid += sent[0].Amount
	escrowTotal += sent[0].Amount
	if inv.Paid == inv.Amount {
		inv.Status = StatusPaid
		inv.PaidAt = time.Now().Unix()
		paidCount++
	}
	return inv.Paid
}

// Release lets the seller withdraw the escrowed amount of a PAID invoice.
// Exactly once: the status flips before coins move.
func Release(cur realm, id int) int64 {
	inv := mustGet(id)
	require(cur.Previous().Address() == inv.Seller, "only the seller can release")
	require(inv.Status == StatusPaid, "invoice is not fully paid")
	amount := inv.Amount
	inv.Status = StatusReleased
	escrowTotal -= amount
	releasedTotal += amount
	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(cur.Address(), inv.Seller, chain.NewCoins(chain.NewCoin(Denom, amount)))
	return amount
}

// Cancel lets the seller void an OPEN invoice that has received nothing.
func Cancel(cur realm, id int) {
	inv := mustGet(id)
	require(cur.Previous().Address() == inv.Seller, "only the seller can cancel")
	require(inv.Status == StatusOpen, "only an open invoice can be cancelled")
	require(inv.Paid == 0, "invoice already has payments; payers refund after expiry")
	inv.Status = StatusCancelled
}

// Refund returns the caller's own contribution after an invoice expires
// without being fully paid. Each payer claims independently, exactly once.
func Refund(cur realm, id int) int64 {
	inv := mustGet(id)
	require(inv.Status == StatusOpen, "only an unpaid open invoice can refund")
	require(time.Now().Unix() >= inv.ExpiresAt, "invoice has not expired yet")
	payer := cur.Previous().Address()
	key := contributionKey(id, payer)
	amount := contributions[key]
	require(amount > 0, "nothing to refund for this payer")
	contributions[key] = 0
	inv.Refunded += amount
	escrowTotal -= amount
	refundedTotal += amount
	if inv.Refunded == inv.Paid {
		inv.Status = StatusRefunded
	}
	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(cur.Address(), payer, chain.NewCoins(chain.NewCoin(Denom, amount)))
	return amount
}

// GetInvoice returns a one-line machine-readable summary of an invoice.
func GetInvoice(id int) string {
	inv, ok := invoices[id]
	if !ok {
		return "not found"
	}
	return "id=" + strconv.Itoa(inv.ID) +
		" status=" + inv.Status +
		" amount=" + strconv.FormatInt(inv.Amount, 10) + Denom +
		" paid=" + strconv.FormatInt(inv.Paid, 10) + Denom +
		" remaining=" + strconv.FormatInt(inv.Amount-inv.Paid, 10) + Denom +
		" seller=" + string(inv.Seller) +
		" expiresAt=" + strconv.FormatInt(inv.ExpiresAt, 10)
}

// Stats returns realm-wide counters.
func Stats() string {
	return "invoices=" + strconv.Itoa(nextID-1) +
		" paid=" + strconv.Itoa(paidCount) +
		" escrow=" + strconv.FormatInt(escrowTotal, 10) + Denom +
		" released=" + strconv.FormatInt(releasedTotal, 10) + Denom +
		" refunded=" + strconv.FormatInt(refundedTotal, 10) + Denom
}
