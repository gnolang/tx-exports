// Package mintmark_kiosk demonstrates 1-Tx approval-free merchant checkout using
// Gno v1.8.1 native realm coins and non-persistable BankerTypeOriginSend delegation.
package mintmark_kiosk

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/mintmark/v2"
)

const (
	EventItemAdded     = "MintMarkKioskItemAdded"
	EventKioskPurchase = "MintMarkKioskPurchase"

	maxReceipts = 30
)

// Item is a tavern good or guild service payable in a MintMark native banknote.
type Item struct {
	ID          string
	Name        string
	Description string
	Symbol      string
	PriceUnits  int64
	Active      bool
	SalesCount  int64
}

// Receipt records a single 1-Tx approval-free checkout and its instant ugnot settlement.
type Receipt struct {
	ID           int64
	ItemID       string
	ItemName     string
	Buyer        address
	Merchant     address
	Symbol       string
	UnitsPaid    int64
	UgnotSettled int64
	Height       int64
}

var (
	owner        address
	kioskAddr    address
	itemsByID    *avl.Tree // itemID -> *Item
	itemOrder    []string
	receipts     []*Receipt
	nextReceipt  int64
	totalSettled int64
)

func init() {
	owner = unsafe.OriginCaller()
	kioskAddr = unsafe.CurrentRealm().Address()
	initKioskState()
	initKioskRouter()
}

func initKioskState() {
	itemsByID = avl.NewTree()
	itemOrder = nil
	receipts = nil
	nextReceipt = 1
	totalSettled = 0
}

// AddItem registers a purchasable catalog item priced in a registered MintMark
// series. The kiosk does not decide who gets paid: each series issuer binds this
// kiosk realm to a payout address in mintmark.AddMerchant.
func AddItem(cur realm, id, name, description, symbol string, priceUnits int64) {
	if !cur.IsCurrent() {
		panic("realm handle is not current")
	}
	if len(unsafe.OriginSend()) > 0 {
		panic("this function does not accept attached coins")
	}
	if owner != "" && cur.Previous().Address() != owner {
		panic("only kiosk owner can add items")
	}
	if len(id) == 0 || len(id) > 32 {
		panic("item id length must be 1..32")
	}
	if len(name) == 0 || len(name) > 64 {
		panic("item name length must be 1..64")
	}
	if len(description) > 160 {
		panic("item description too long")
	}
	if itemsByID.Has(id) {
		panic("item already exists: " + id)
	}
	if !mintmark.HasSeries(symbol) {
		panic("unknown mintmark series: " + symbol)
	}
	if priceUnits <= 0 {
		panic("price units must be positive")
	}
	// Verify priceUnits * BackingPerUnit does not overflow inside mintmark.Quote
	// so Render() can never panic on this catalog item.
	_, _, _, _ = mintmark.Quote(symbol, priceUnits)

	it := &Item{
		ID:          id,
		Name:        name,
		Description: description,
		Symbol:      symbol,
		PriceUnits:  priceUnits,
		Active:      true,
	}
	itemsByID.Set(id, it)
	itemOrder = append(itemOrder, id)

	chain.Emit(
		EventItemAdded,
		"id", id,
		"symbol", symbol,
		"price_units", strconv.FormatInt(priceUnits, 10),
	)
}

// Buy executes a 1-Tx approval-free checkout: the buyer attaches exact native
// MintMark banknotes via -send; this kiosk constructs a non-persistable
// BankerTypeOriginSend banker and delegates burning + instant ugnot payout to
// mintmark.RedeemWithBanker inside the same transaction.
func Buy(cur realm, itemID string) int64 {
	if !cur.IsCurrent() {
		panic("realm handle is not current")
	}
	if !cur.Previous().IsUserCall() {
		panic("Buy must be called directly by an EOA")
	}

	v := itemsByID.Get(itemID)
	if v == nil {
		panic("item not found: " + itemID)
	}
	it := v.(*Item)
	if !it.Active {
		panic("item is inactive")
	}

	expectedDenom := mintmark.SeriesDenom(it.Symbol)
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != expectedDenom {
		panic("must pay with exact series denom: " + expectedDenom)
	}
	if sent[0].Amount != it.PriceUnits {
		panic("payment amount must equal exact item price")
	}

	// Non-persistable OriginSend banker scoped solely to this transaction's envelope.
	ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	settled := mintmark.RedeemWithBanker(cross(cur), ob, it.Symbol, it.PriceUnits)
	payout := mintmark.MerchantPayout(it.Symbol, cur.Address())

	it.SalesCount++
	totalSettled += settled
	now := runtime.ChainHeight()
	buyer := cur.Previous().Address()

	rcpt := &Receipt{
		ID:           nextReceipt,
		ItemID:       it.ID,
		ItemName:     it.Name,
		Buyer:        buyer,
		Merchant:     payout,
		Symbol:       it.Symbol,
		UnitsPaid:    it.PriceUnits,
		UgnotSettled: settled,
		Height:       now,
	}
	nextReceipt++
	receipts = append(receipts, rcpt)
	if len(receipts) > maxReceipts {
		receipts = receipts[len(receipts)-maxReceipts:]
	}

	chain.Emit(
		EventKioskPurchase,
		"receipt_id", strconv.FormatInt(rcpt.ID, 10),
		"item_id", it.ID,
		"buyer", buyer.String(),
		"merchant", payout.String(),
		"symbol", it.Symbol,
		"units", strconv.FormatInt(it.PriceUnits, 10),
		"ugnot_settled", strconv.FormatInt(settled, 10),
	)
	return settled
}

// KioskAddress returns the on-chain package address to pass to mintmark.AddMerchant.
func KioskAddress() address {
	return kioskAddr
}

// ItemCount returns the number of registered catalog items.
func ItemCount() int {
	return len(itemOrder)
}

// ReceiptCount returns the total number of completed 1-Tx purchases.
func ReceiptCount() int {
	return int(nextReceipt - 1)
}
