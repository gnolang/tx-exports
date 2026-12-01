// Package btcswap trades GNOT for bitcoin with no custodian, bridge or oracle.
//
// A seller locks GNOT here and names a Bitcoin address. A buyer reserves the
// order with a small GNOT deposit and is told an exact amount of satoshis to
// pay. The buyer pays that amount on Bitcoin. Once the payment has enough
// confirmations, anyone submits the raw transaction and its Merkle proof:
// this realm parses the transaction, checks that it pays the seller's address
// the exact amount, and asks the btcrelay realm (which verifies Bitcoin
// headers itself) whether the transaction sits in the best chain. If so, the
// GNOT and the deposit go to the buyer.
//
// Deadlines are counted in Bitcoin blocks, read from the relay.
package btcswap

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	btcspv "gno.land/p/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/btcspv/v2"
	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcrelay"
)

const (
	MinConfirmations = 6         // Bitcoin confirmations required before a claim
	PayWindow        = 12        // blocks after reserving in which the payment must be mined (~2 h)
	ClaimGrace       = 12        // extra blocks a buyer has to claim before a reservation can be expired
	MinOrderUgnot    = 1_000_000 // 1 GNOT
	MaxOrderUgnot    = 1_000_000_000 // 1,000 GNOT: caps what a light-client (SPV) proof secures per order
	MinPriceSats     = 1_000     // keeps payments well above Bitcoin's dust limit
	MinDepositUgnot  = 1_000_000 // 1 GNOT
	DepositBps       = 100       // deposit is 1% of the order, at least MinDepositUgnot
	MaxRelayLag      = 3 * 60 * 60 // refuse reservations while the relay's tip is older than this (seconds)
)

var (
	ErrUserCallOnly   = errors.New("btcswap: call directly with gnokey maketx call (no intermediate realm)")
	ErrBadPayment     = errors.New("btcswap: send exactly the required ugnot and nothing else")
	ErrOrderTooSmall  = errors.New("btcswap: order below the minimum size")
	ErrOrderTooLarge  = errors.New("btcswap: order above the maximum size")
	ErrRelayStale     = errors.New("btcswap: the Bitcoin relay is behind; try again once it has caught up")
	ErrPriceTooSmall  = errors.New("btcswap: price below the minimum")
	ErrAddressUsed    = errors.New("btcswap: this Bitcoin address was already used by an order; use a fresh one")
	ErrNoOrder        = errors.New("btcswap: no such order")
	ErrNotOpen        = errors.New("btcswap: order is not open")
	ErrNotReserved    = errors.New("btcswap: order has no active reservation")
	ErrNotSeller      = errors.New("btcswap: only the seller can do this")
	ErrOwnOrder       = errors.New("btcswap: the seller cannot reserve their own order")
	ErrOutsideWindow  = errors.New("btcswap: payment block is outside the reservation window")
	ErrWrongAmount    = errors.New("btcswap: transaction does not pay the exact amount to the seller's address")
	ErrTxUsed         = errors.New("btcswap: this Bitcoin transaction was already used")
	ErrNotConfirmed   = errors.New("btcswap: transaction is not confirmed in the relay's best chain")
	ErrTooEarlyExpire = errors.New("btcswap: reservation can still be claimed")
)

// Reservation is one buyer's claim on an order.
type Reservation struct {
	Buyer    address
	Deposit  int64  // ugnot held until claim (returned) or expiry (paid to seller)
	Sats     uint64 // exact satoshis the buyer must pay
	After    uint64 // relay tip when reserved: the payment must be in a later block
	Deadline uint64 // last block height the payment may be in
}

// Order is GNOT offered for bitcoin.
type Order struct {
	ID           uint64
	Seller       address
	Amount       int64 // ugnot locked
	PriceSats    uint64
	BTCAddress   string
	script       string // scriptPubKey of BTCAddress
	Status       string // open, reserved, filled, cancelled
	Res          *Reservation
	Reservations uint64 // how many times the order was reserved (makes each amount unique)
	FilledTx     string
}

var (
	orders      = avl.NewTree() // id (8-byte big-endian) -> *Order
	usedScripts = avl.NewTree() // scriptPubKey -> order id
	usedTxs     = avl.NewTree() // txid (32 raw bytes) -> order id
	nextID      uint64
)

// netParams follows the relay's network, so the same code serves mainnet
// (bc1… addresses) and testnet4 (tb1… addresses).
func netParams() btcspv.Params {
	if btcrelay.Network() == btcspv.Testnet4().Name {
		return btcspv.Testnet4()
	}
	return btcspv.Mainnet()
}

// CreateOrder locks the attached ugnot as an order paid for with priceSats
// satoshis at btcAddress (a native segwit or taproot address that was never
// used by another order). Returns the order id.
func CreateOrder(cur realm, priceSats uint64, btcAddress string) uint64 {
	seller := userCaller(cur)
	amount := sentUgnot()
	if amount < MinOrderUgnot {
		panic(ErrOrderTooSmall)
	}
	if amount > MaxOrderUgnot {
		panic(ErrOrderTooLarge)
	}
	if priceSats < MinPriceSats {
		panic(ErrPriceTooSmall)
	}
	script, err := btcspv.AddressScript(btcAddress, netParams())
	if err != nil {
		panic(err)
	}
	if usedScripts.Has(string(script)) {
		panic(ErrAddressUsed)
	}
	nextID++
	o := &Order{ID: nextID, Seller: seller, Amount: amount, PriceSats: priceSats,
		BTCAddress: btcAddress, script: string(script), Status: "open"}
	orders.Set(idKey(o.ID), o)
	usedScripts.Set(string(script), o.ID)
	chain.Emit("OrderCreated", "id", u64(o.ID), "seller", o.Seller.String(),
		"ugnot", strconv.FormatInt(amount, 10), "sats", u64(priceSats))
	return o.ID
}

// CancelOrder returns the GNOT of an open order to its seller.
func CancelOrder(cur realm, id uint64) {
	o := mustOrder(id)
	if cur.Previous().Address() != o.Seller {
		panic(ErrNotSeller)
	}
	if o.Status != "open" {
		panic(ErrNotOpen)
	}
	o.Status = "cancelled"
	send(cur, o.Seller, o.Amount)
	chain.Emit("OrderCancelled", "id", u64(id))
}

// Reserve claims an open order for the caller, who attaches the deposit
// (DepositFor). Returns the exact satoshis to pay to the order's address in
// a Bitcoin block above the current relay tip and at most PayWindow above it.
func Reserve(cur realm, id uint64) uint64 {
	buyer := userCaller(cur)
	o := mustOrder(id)
	if o.Status != "open" {
		panic(ErrNotOpen)
	}
	if buyer == o.Seller {
		panic(ErrOwnOrder)
	}
	deposit := DepositFor(id)
	if sentUgnot() != deposit {
		panic(ErrBadPayment)
	}
	// A stale relay would place the deadline in the past of the real chain,
	// leaving the buyer little or no time to pay.
	if time.Now().Unix()-int64(btcrelay.TipTime()) > MaxRelayLag {
		panic(ErrRelayStale)
	}
	tip, _ := btcrelay.Tip()
	o.Reservations++
	o.Res = &Reservation{
		Buyer:    buyer,
		Deposit:  deposit,
		Sats:     o.PriceSats + o.Reservations, // unique per reservation, so an old payment never fits a new one
		After:    tip,
		Deadline: tip + PayWindow,
	}
	o.Status = "reserved"
	chain.Emit("OrderReserved", "id", u64(id), "buyer", buyer.String(),
		"sats", u64(o.Res.Sats), "deadline", u64(o.Res.Deadline))
	return o.Res.Sats
}

// Claim settles a reserved order. Anyone may call it: the GNOT always goes
// to the reserving buyer. rawTxHex is the payment transaction (witness data
// allowed); height is its block; proofHex and index are its Merkle proof
// as mempool.space returns it (siblings in display order, concatenated).
func Claim(cur realm, id uint64, rawTxHex string, height uint64, proofHex string, index uint32) {
	o := mustOrder(id)
	if o.Status != "reserved" || o.Res == nil {
		panic(ErrNotReserved)
	}
	r := o.Res
	if height <= r.After || height > r.Deadline {
		panic(ErrOutsideWindow)
	}
	raw, err := hex.DecodeString(rawTxHex)
	if err != nil {
		panic(err)
	}
	tx, err := btcspv.ParseTx(raw)
	if err != nil {
		panic(err)
	}
	if usedTxs.Has(string(tx.TxID[:])) {
		panic(ErrTxUsed)
	}
	if tx.PaidTo([]byte(o.script)) != r.Sats {
		panic(ErrWrongAmount)
	}
	txid := tx.TxID.Hex()
	if !btcrelay.VerifyTx(txid, height, proofHex, index, MinConfirmations) {
		panic(ErrNotConfirmed)
	}
	usedTxs.Set(string(tx.TxID[:]), id)
	o.Status = "filled"
	o.FilledTx = txid
	o.Res = nil
	send(cur, r.Buyer, o.Amount+r.Deposit)
	chain.Emit("OrderFilled", "id", u64(id), "buyer", r.Buyer.String(), "btc_tx", txid)
}

// Expire ends a reservation whose payment window and claim grace have
// passed without a claim. The deposit goes to the seller and the order
// reopens. Anyone may call it.
func Expire(cur realm, id uint64) {
	o := mustOrder(id)
	if o.Status != "reserved" || o.Res == nil {
		panic(ErrNotReserved)
	}
	tip, _ := btcrelay.Tip()
	if tip < o.Res.Deadline+MinConfirmations+ClaimGrace {
		panic(ErrTooEarlyExpire)
	}
	deposit := o.Res.Deposit
	o.Res = nil
	o.Status = "open"
	send(cur, o.Seller, deposit)
	chain.Emit("ReservationExpired", "id", u64(id))
}

// DepositFor returns the ugnot a buyer must attach to Reserve this order.
func DepositFor(id uint64) int64 {
	o := mustOrder(id)
	d := o.Amount * DepositBps / 10_000
	if d < MinDepositUgnot {
		d = MinDepositUgnot
	}
	return d
}

// GetOrder returns a copy of an order (nil if it does not exist).
func GetOrder(id uint64) *Order {
	v := orders.Get(idKey(id))
	if v == nil {
		return nil
	}
	c := *v.(*Order)
	if c.Res != nil {
		r := *c.Res
		c.Res = &r
	}
	return &c
}

// OrderJSON returns one order as JSON ("null" if it does not exist).
func OrderJSON(id uint64) string {
	v := orders.Get(idKey(id))
	if v == nil {
		return "null"
	}
	return orderJSON(v.(*Order))
}

// OrdersJSON returns up to max orders, newest first, as a JSON array.
// status filters by status ("" for all).
func OrdersJSON(status string, max int) string {
	if max <= 0 || max > 100 {
		max = 100
	}
	parts := make([]string, 0, max)
	orders.ReverseIterate("", "", func(_ string, v any) bool {
		o := v.(*Order)
		if status == "" || o.Status == status {
			parts = append(parts, orderJSON(o))
		}
		return len(parts) >= max
	})
	return "[" + strings.Join(parts, ",") + "]"
}

// ConfigJSON returns the swap's rules and the relay's state as JSON.
func ConfigJSON() string {
	tip, _ := btcrelay.Tip()
	return `{"network":"` + btcrelay.Network() + `","relay_tip":` + u64(tip) +
		`,"relay_tip_time":` + u64(uint64(btcrelay.TipTime())) +
		`,"min_confirmations":` + u64(MinConfirmations) + `,"pay_window":` + u64(PayWindow) +
		`,"claim_grace":` + u64(ClaimGrace) + `,"min_order_ugnot":` + i64(MinOrderUgnot) +
		`,"max_order_ugnot":` + i64(MaxOrderUgnot) + `,"min_price_sats":` + u64(MinPriceSats) +
		`,"min_deposit_ugnot":` + i64(MinDepositUgnot) + `,"deposit_bps":` + u64(DepositBps) + `}`
}

func orderJSON(o *Order) string {
	s := `{"id":` + u64(o.ID) + `,"seller":"` + o.Seller.String() + `","ugnot":` + i64(o.Amount) +
		`,"price_sats":` + u64(o.PriceSats) + `,"btc_address":"` + o.BTCAddress + `","status":"` + o.Status +
		`","reservations":` + u64(o.Reservations) + `,"deposit_ugnot":` + i64(DepositFor(o.ID)) +
		`,"filled_tx":"` + o.FilledTx + `","reservation":`
	if o.Res == nil {
		return s + "null}"
	}
	r := o.Res
	return s + `{"buyer":"` + r.Buyer.String() + `","deposit_ugnot":` + i64(r.Deposit) + `,"sats":` + u64(r.Sats) +
		`,"after":` + u64(r.After) + `,"deadline":` + u64(r.Deadline) + `}}`
}

func i64(v int64) string { return strconv.FormatInt(v, 10) }

// --- helpers ---

func userCaller(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrUserCallOnly)
	}
	return prev.Address()
}

// sentUgnot returns the ugnot attached to this call; anything else is refused.
func sentUgnot() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic(ErrBadPayment)
	}
	return sent[0].Amount
}

func send(cur realm, to address, ugnot int64) {
	if ugnot <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: ugnot}})
}

func mustOrder(id uint64) *Order {
	v := orders.Get(idKey(id))
	if v == nil {
		panic(ErrNoOrder)
	}
	return v.(*Order)
}

func idKey(id uint64) string {
	b := []byte{byte(id >> 56), byte(id >> 48), byte(id >> 40), byte(id >> 32),
		byte(id >> 24), byte(id >> 16), byte(id >> 8), byte(id)}
	return string(b)
}

func u64(v uint64) string { return strconv.FormatUint(v, 10) }
