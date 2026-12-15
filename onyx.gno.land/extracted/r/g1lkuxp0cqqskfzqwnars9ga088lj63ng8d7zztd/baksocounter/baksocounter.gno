// Package baksocounter is Bakso Counter: Slamet's little meatball-soup
// warung (street-food stall), running as a realm on Gno.land.
//
// The whole stall lives on-chain:
//   - a menu board with prices in ugnot,
//   - an order queue: customers pay into escrow, the cook works the queue,
//     payment is released to the owner only when the bowl is served,
//   - full refunds if an order is cancelled before serving,
//   - loyalty stamps: every served bowl earns a stamp, 10 stamps = 1 free bowl,
//   - star ratings and comments from served customers,
//   - a tip jar for the cook and a regulars' leaderboard.
//
// Payment safety follows the official Gno guidance: payable entry points
// require a direct user call (IsUserCall) BEFORE reading the OriginSend
// envelope, because OriginSend describes the original transaction's coins,
// which only provably landed at this realm for a pure EOA caller. Escrowed
// coins are moved with a RealmSend banker, and every payout checks the
// realm balance first. State is always updated before coins move.
//
// Built for the Gnome Tavern Hackathon (DoraHacks), Onyx testnet.
package baksocounter

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// Denom is the only coin this stall accepts.
const Denom = "ugnot"

// Owner runs the stall: menu, opening hours, cancellations, sweep.
const Owner = address("g1lkuxp0cqqskfzqwnars9ga088lj63ng8d7zztd")

const (
	maxMenuItems   = 50
	maxQtyPerOrder = 20
	maxNoteLen     = 140
	maxCommentLen  = 200
	maxNameLen     = 60
	stampsForFree  = 10
	minPriceUgnot  = 1000      // 0.001 GNOT
	maxPriceUgnot  = 100000000 // 100 GNOT, sanity cap for a bowl of soup
)

// OrderStatus is the life cycle of one order.
type OrderStatus int

const (
	StatusQueued OrderStatus = iota
	StatusCooking
	StatusServed
	StatusCancelled
)

func (s OrderStatus) String() string {
	switch s {
	case StatusQueued:
		return "queued"
	case StatusCooking:
		return "cooking"
	case StatusServed:
		return "served"
	case StatusCancelled:
		return "cancelled"
	}
	return "unknown"
}

// MenuItem is one dish on the board.
type MenuItem struct {
	ID          int
	Name        string
	Description string
	PriceUgnot  int64
	Spice       int // 0..5 chillies
	Available   bool
	Sold        int // bowls served, all time
}

// Ticket is one customer's ticket in the queue.
type Ticket struct {
	ID         int
	Customer   address
	ItemID     int
	ItemName   string // snapshot: menu edits never rewrite history
	Qty        int
	TotalUgnot int64 // escrowed amount; 0 for a free loyalty bowl
	FreeBowl   bool
	Note       string
	Status     OrderStatus
	Rated      bool
	Stars      int
	Comment    string
}

// Regular tracks one customer's loyalty card.
type Regular struct {
	Addr        address
	Stamps      int
	BowlsServed int
	FreeBowls   int
	SpentUgnot  int64
}

var (
	stallOpen   = true
	cook        = Owner
	menu        []MenuItem
	orders      []Ticket
	regulars    []Regular
	regularIdx  = map[address]int{}
	revenue     int64 // ugnot released to the owner from served orders
	tipsTotal   int64 // ugnot forwarded to the cook
	escrowHeld  int64 // ugnot currently locked for unserved orders
	servedCount int
	ratingSum   int
	ratingCount int
)

func init() {
	addMenuItem("Bakso Biasa", "Classic beef meatball soup, clear broth, fried shallots.", 500000, 1)
	addMenuItem("Bakso Urat", "Tendon meatballs with a proper chew. The regulars' favourite.", 800000, 2)
	addMenuItem("Bakso Telur", "A whole egg hidden inside the meatball.", 900000, 1)
	addMenuItem("Bakso Lava", "Chilli-packed meatball. Sign the waiver, ring the bell if you finish.", 1200000, 5)
	addMenuItem("Mie Ayam Bakso", "Chicken noodles plus two meatballs on top.", 1000000, 2)
	addMenuItem("Es Teh Manis", "Sweet iced tea. Non-negotiable pairing.", 100000, 0)
	addMenuItem("Kerupuk", "Crackers for crunch. Order two, thank us later.", 50000, 0)
}

func addMenuItem(name, desc string, price int64, spice int) int {
	id := len(menu) + 1
	menu = append(menu, MenuItem{
		ID: id, Name: name, Description: desc,
		PriceUgnot: price, Spice: spice, Available: true,
	})
	return id
}

// ---------- helpers ----------

func caller(cur realm) address { return cur.Previous().Address() }

// whoAmI exposes caller identity to same-package tests, where the test
// realm's Previous() differs from what a crossing call sees.
func whoAmI(cur realm) address { return caller(cur) }

func mustOwner(cur realm) {
	if caller(cur) != Owner {
		panic("only the stall owner can do that")
	}
}

func mustCookOrOwner(cur realm) {
	c := caller(cur)
	if c != cook && c != Owner {
		panic("only the cook or the owner can do that")
	}
}

// mustUserCall guards every payable entry point. See package doc.
func mustUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("payable functions must be called directly by a user (maketx call)")
	}
}

// attachedUgnot validates the send envelope: exactly one coin, ugnot.
func attachedUgnot() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("attach exactly one coin: -send <amount>ugnot")
	}
	if sent[0].Amount <= 0 {
		panic("attached amount must be positive")
	}
	return sent[0].Amount
}

func mustNoCoinsAttached() {
	if len(unsafe.OriginSend()) != 0 {
		panic("do not attach coins to this call")
	}
}

// payOut moves escrowed/held ugnot out of the realm, balance-checked.
func payOut(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(cur.Address(), Denom) < amount {
		panic("realm balance below payout amount")
	}
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(Denom, amount)))
}

func regularFor(addr address) *Regular {
	if i, ok := regularIdx[addr]; ok {
		return &regulars[i]
	}
	regulars = append(regulars, Regular{Addr: addr})
	regularIdx[addr] = len(regulars) - 1
	return &regulars[len(regulars)-1]
}

func findItem(itemID int) *MenuItem {
	if itemID < 1 || itemID > len(menu) {
		panic("no such menu item")
	}
	return &menu[itemID-1]
}

func findOrder(orderID int) *Ticket {
	if orderID < 1 || orderID > len(orders) {
		panic("no such order")
	}
	return &orders[orderID-1]
}

func checkText(s string, max int, what string) string {
	s = strings.TrimSpace(s)
	if len(s) > max {
		panic(what + " too long (max " + strconv.Itoa(max) + " chars)")
	}
	return s
}

// ---------- owner / cook admin ----------

// AddMenuItem puts a new dish on the board. Owner only.
func AddMenuItem(cur realm, name, description string, priceUgnot int64, spice int) int {
	mustOwner(cur)
	mustNoCoinsAttached()
	if len(menu) >= maxMenuItems {
		panic("menu board is full")
	}
	name = checkText(name, maxNameLen, "name")
	if name == "" {
		panic("name required")
	}
	description = checkText(description, maxCommentLen, "description")
	if priceUgnot < minPriceUgnot || priceUgnot > maxPriceUgnot {
		panic("price out of range")
	}
	if spice < 0 || spice > 5 {
		panic("spice must be 0..5")
	}
	return addMenuItem(name, description, priceUgnot, spice)
}

// SetPrice changes a dish price. Existing orders keep their snapshot. Owner only.
func SetPrice(cur realm, itemID int, priceUgnot int64) {
	mustOwner(cur)
	mustNoCoinsAttached()
	if priceUgnot < minPriceUgnot || priceUgnot > maxPriceUgnot {
		panic("price out of range")
	}
	findItem(itemID).PriceUgnot = priceUgnot
}

// SetAvailable marks a dish sold out or back on. Owner only.
func SetAvailable(cur realm, itemID int, available bool) {
	mustOwner(cur)
	mustNoCoinsAttached()
	findItem(itemID).Available = available
}

// SetStallOpen opens or closes the stall. Closing never blocks refunds,
// serving existing orders, or ratings. Owner only.
func SetStallOpen(cur realm, open bool) {
	mustOwner(cur)
	mustNoCoinsAttached()
	stallOpen = open
}

// SetCook hands the ladle to another address (tips go to the cook). Owner only.
func SetCook(cur realm, newCook address) {
	mustOwner(cur)
	mustNoCoinsAttached()
	cook = newCook
}

// Sweep sends stray ugnot (sent to the realm outside Order/TipCook, above
// what escrow owes customers) to the owner. Owner only.
func Sweep(cur realm) int64 {
	mustOwner(cur)
	mustNoCoinsAttached()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	balance := b.GetCoin(cur.Address(), Denom)
	stray := balance - escrowHeld
	if stray <= 0 {
		return 0
	}
	b.SendCoins(cur.Address(), Owner, chain.NewCoins(chain.NewCoin(Denom, stray)))
	return stray
}

// ---------- ordering ----------

// Order places a ticket in the queue. Attach the total price:
//
//	gnokey maketx call -pkgpath <path> -func Order -args <itemID> -args <qty> \
//	  -args "<note>" -send <total>ugnot ...
//
// Coins sit in escrow: released to the owner when served, refunded in full
// if cancelled before serving. Overpayment is refunded in the same tx.
func Order(cur realm, itemID, qty int, note string) int {
	mustUserCall(cur)
	if !stallOpen {
		panic("the stall is closed")
	}
	item := findItem(itemID)
	if !item.Available {
		panic("sold out: " + item.Name)
	}
	if qty < 1 || qty > maxQtyPerOrder {
		panic("qty must be 1.." + strconv.Itoa(maxQtyPerOrder))
	}
	note = checkText(note, maxNoteLen, "note")
	total := item.PriceUgnot * int64(qty)
	sent := attachedUgnot()
	if sent < total {
		panic("underpaid: need " + strconv.FormatInt(total, 10) + "ugnot")
	}
	// Balance cross-check: the envelope must really be sitting here.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(cur.Address(), Denom) < escrowHeld+total {
		panic("payment did not land at the realm")
	}
	id := placeOrder(caller(cur), item, qty, total, false, note)
	escrowHeld += total
	if excess := sent - total; excess > 0 {
		payOut(cur, caller(cur), excess)
	}
	return id
}

// RedeemFreeBowl spends 10 loyalty stamps on a free bowl of any available
// dish. No coins attached; the ticket joins the same queue.
func RedeemFreeBowl(cur realm, itemID int, note string) int {
	mustNoCoinsAttached()
	if !stallOpen {
		panic("the stall is closed")
	}
	item := findItem(itemID)
	if !item.Available {
		panic("sold out: " + item.Name)
	}
	note = checkText(note, maxNoteLen, "note")
	reg := regularFor(caller(cur))
	if reg.Stamps < stampsForFree {
		panic("need " + strconv.Itoa(stampsForFree) + " stamps, you have " + strconv.Itoa(reg.Stamps))
	}
	reg.Stamps -= stampsForFree
	reg.FreeBowls++
	return placeOrder(caller(cur), item, 1, 0, true, note)
}

func placeOrder(customer address, item *MenuItem, qty int, total int64, free bool, note string) int {
	id := len(orders) + 1
	orders = append(orders, Ticket{
		ID: id, Customer: customer, ItemID: item.ID, ItemName: item.Name,
		Qty: qty, TotalUgnot: total, FreeBowl: free, Note: note,
		Status: StatusQueued,
	})
	regularFor(customer) // make sure the loyalty card exists
	return id
}

// StartCooking moves a queued ticket to the stove. Cook or owner.
func StartCooking(cur realm, orderID int) {
	mustCookOrOwner(cur)
	mustNoCoinsAttached()
	o := findOrder(orderID)
	if o.Status != StatusQueued {
		panic("order is not queued")
	}
	o.Status = StatusCooking
}

// Serve hands the bowl over: escrow releases to the owner, the customer
// earns one stamp per bowl. Cook or owner.
func Serve(cur realm, orderID int) {
	mustCookOrOwner(cur)
	mustNoCoinsAttached()
	o := findOrder(orderID)
	if o.Status != StatusQueued && o.Status != StatusCooking {
		panic("order cannot be served from status " + o.Status.String())
	}
	// State first, money second.
	o.Status = StatusServed
	servedCount++
	menu[o.ItemID-1].Sold += o.Qty
	reg := regularFor(o.Customer)
	reg.BowlsServed += o.Qty
	if !o.FreeBowl {
		reg.Stamps += o.Qty
		reg.SpentUgnot += o.TotalUgnot
	}
	if o.TotalUgnot > 0 {
		escrowHeld -= o.TotalUgnot
		revenue += o.TotalUgnot
		payOut(cur, Owner, o.TotalUgnot)
	}
}

// CancelOrder refunds an unserved ticket in full. Customers may cancel
// their own queued order; the owner may cancel any unserved order
// (e.g. the stall has to close early). Free bowls return their stamps.
func CancelOrder(cur realm, orderID int) {
	mustNoCoinsAttached()
	o := findOrder(orderID)
	c := caller(cur)
	if o.Status == StatusServed || o.Status == StatusCancelled {
		panic("order already " + o.Status.String())
	}
	if c == o.Customer {
		if o.Status != StatusQueued {
			panic("already cooking: ask the cook")
		}
	} else if c != Owner {
		panic("only the customer or the owner can cancel")
	}
	o.Status = StatusCancelled
	if o.FreeBowl {
		reg := regularFor(o.Customer)
		reg.Stamps += stampsForFree
		reg.FreeBowls--
	}
	if o.TotalUgnot > 0 {
		escrowHeld -= o.TotalUgnot
		payOut(cur, o.Customer, o.TotalUgnot)
	}
}

// Rate leaves 1..5 stars and a comment on a served order. Customer only, once.
func Rate(cur realm, orderID, stars int, comment string) {
	mustNoCoinsAttached()
	o := findOrder(orderID)
	if caller(cur) != o.Customer {
		panic("only the customer who ate it can rate it")
	}
	if o.Status != StatusServed {
		panic("eat first, rate after")
	}
	if o.Rated {
		panic("already rated")
	}
	if stars < 1 || stars > 5 {
		panic("stars must be 1..5")
	}
	o.Rated = true
	o.Stars = stars
	o.Comment = checkText(comment, maxCommentLen, "comment")
	ratingSum += stars
	ratingCount++
}

// TipCook forwards attached ugnot straight to the cook and logs it.
func TipCook(cur realm, note string) int64 {
	mustUserCall(cur)
	note = checkText(note, maxNoteLen, "note")
	amount := attachedUgnot()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(cur.Address(), Denom) < escrowHeld+amount {
		panic("tip did not land at the realm")
	}
	tipsTotal += amount
	payOut(cur, cook, amount)
	return amount
}

// ---------- read API (non-crossing, queryable) ----------

// MenuCount returns how many dishes are on the board.
func MenuCount() int { return len(menu) }

// OrderCount returns how many tickets exist, all time.
func OrderCount() int { return len(orders) }

// QueueLength returns tickets waiting or cooking.
func QueueLength() int {
	n := 0
	for _, o := range orders {
		if o.Status == StatusQueued || o.Status == StatusCooking {
			n++
		}
	}
	return n
}

// StampsOf returns a customer's loyalty stamp balance.
func StampsOf(addr address) int {
	if i, ok := regularIdx[addr]; ok {
		return regulars[i].Stamps
	}
	return 0
}

// Stats returns headline numbers: served, revenue ugnot, tips ugnot,
// escrow held ugnot, rating sum, rating count.
func Stats() (int, int64, int64, int64, int, int) {
	return servedCount, revenue, tipsTotal, escrowHeld, ratingSum, ratingCount
}

// IsOpen reports whether the stall accepts new orders.
func IsOpen() bool { return stallOpen }

// Cook returns the current cook's address.
func Cook() address { return cook }
