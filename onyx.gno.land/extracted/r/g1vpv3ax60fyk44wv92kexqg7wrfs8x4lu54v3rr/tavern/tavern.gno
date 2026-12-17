// Package tavern implements The Tavern: a small on-chain tavern on
// Gno.land. Patrons check in under a display name, order food and drink
// from a priced menu (paid in ugnot, overpayment refunded), leave tips
// in the tip jar, and sign the guestbook. A rotating "house special"
// gives 25% off one menu item at a time.
//
// The realm holds no admin keys and has no owner-only functions: every
// state transition is driven by the caller's own check-in, payment, or
// signature. Coins paid for orders stay in the realm account as the
// tavern's till; tips accumulate in the same account as the tip jar.
package tavern

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// ---------------------------------------------------------------------------
// Menu
// ---------------------------------------------------------------------------

// MenuItem is one line of the tavern menu. Price is in ugnot
// (1 GNOT = 1_000_000 ugnot).
type MenuItem struct {
	Name  string
	Price int64
	Blurb string
}

var menu = []MenuItem{
	{"Gnome Ale", 1_000_000, "Frothy, golden, allegedly brewed by gnomes."},
	{"Honey Mead", 1_500_000, "Sweet mead from the apiary behind the tavern."},
	{"Mushroom Stew", 2_000_000, "Slow-cooked forest mushrooms and root vegetables."},
	{"Berry Pie", 1_200_000, "Wild berries in a flaky crust, served warm."},
	{"Roast Boar Platter", 3_000_000, "The full feast: boar, potatoes, and gravy."},
	{"Spring Water", 200_000, "Cold and clear, straight from the well."},
}

// specialSpanBlocks is how long one house special lasts, in blocks.
// On Onyx (~5s blocks) 100 blocks is roughly eight minutes.
const specialSpanBlocks = 100

// specialIndex returns the menu index of the current house special.
// It is a pure function of chain height, so every caller agrees on it.
func specialIndex() int {
	return int(runtime.ChainHeight()/specialSpanBlocks) % len(menu)
}

// effectivePrice returns what a patron actually pays for item i right
// now: the list price, or 25% off when i is the house special.
func effectivePrice(i int) int64 {
	price := menu[i].Price
	if i == specialIndex() {
		price = price * 3 / 4
	}
	return price
}

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------

// Patron is a registered tavern guest.
type Patron struct {
	Addr      address
	Name      string
	Visits    int
	Orders    int
	Spent     int64 // ugnot spent on orders (net of refunds)
	Tipped    int64 // ugnot left in the tip jar
	FirstSeen int64 // chain height of first check-in
	LastSeen  int64 // chain height of last activity
}

// OrderRecord is one served order, kept for the "fresh from the
// kitchen" feed.
type OrderRecord struct {
	PatronName string
	ItemName   string
	Price      int64 // ugnot actually paid (after any special discount)
	Height     int64
}

// GuestEntry is one guestbook signature.
type GuestEntry struct {
	PatronName string
	Message    string
	Height     int64
}

const (
	maxOrdersLog = 30 // orders kept in the recent-orders feed
	maxGuestbook = 20 // guestbook entries kept
)

var (
	patrons     map[address]*Patron
	patronOrder []address // addresses in first-check-in order
	itemSales   []int     // per menu index: orders served
	ordersLog   []OrderRecord
	guestbook   []GuestEntry
	totalOrders int
	tipJar      int64 // ugnot tipped, all time
)

func init() {
	patrons = make(map[address]*Patron)
	itemSales = make([]int, len(menu))
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

// sentUgnot returns how much ugnot the origin (user) call carried.
// It is only meaningful in functions guarded by IsUserCall, which is
// every function that reads it.
func sentUgnot() int64 {
	sent := unsafe.OriginSend()
	for _, c := range sent {
		if c.Denom == "ugnot" {
			return c.Amount
		}
	}
	return 0
}

// requireUserCaller enforces that a payable function was invoked by a
// direct user call (maketx call), not via another realm or an
// ephemeral `maketx run` realm, which could otherwise consume the
// origin-send envelope before this function reads it.
func requireUserCaller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("tavern: this action must come from a direct user call")
	}
	return cur.Previous().Address()
}

func requirePatron(addr address) *Patron {
	p, ok := patrons[addr]
	if !ok {
		panic("tavern: check in first with CheckIn")
	}
	return p
}

// validateName checks a display name: 3-20 characters of letters,
// digits, spaces, underscores or hyphens, with at least one letter or
// digit. The tight allowlist also keeps names safe to render as
// markdown.
func validateName(name string) string {
	name = strings.TrimSpace(name)
	if len(name) < 3 || len(name) > 20 {
		panic("tavern: name must be 3-20 characters")
	}
	hasAlnum := false
	for _, r := range name {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9':
			hasAlnum = true
		case r == ' ' || r == '_' || r == '-':
		default:
			panic("tavern: name may only contain letters, digits, spaces, '_' and '-'")
		}
	}
	if !hasAlnum {
		panic("tavern: name must contain a letter or digit")
	}
	return name
}

// validateMessage checks a guestbook message: 1-140 characters, no
// newlines or control characters (it is rendered inside markdown).
func validateMessage(msg string) string {
	msg = strings.TrimSpace(msg)
	if len(msg) < 1 || len(msg) > 140 {
		panic("tavern: guestbook message must be 1-140 characters")
	}
	for _, r := range msg {
		if r < ' ' || r == 0x7f {
			panic("tavern: guestbook message must be single-line printable text")
		}
	}
	return msg
}

// ---------------------------------------------------------------------------
// Actions
// ---------------------------------------------------------------------------

// CheckIn registers the caller as a patron under a display name, or
// updates the name and counts a new visit for a returning patron.
func CheckIn(cur realm, name string) string {
	caller := cur.Previous().Address()
	name = validateName(name)
	height := runtime.ChainHeight()
	if p, ok := patrons[caller]; ok {
		p.Name = name
		p.Visits++
		p.LastSeen = height
		return "Welcome back, " + name + "! This is visit #" +
			strconv.Itoa(p.Visits) + "."
	}
	patrons[caller] = &Patron{
		Addr:      caller,
		Name:      name,
		Visits:    1,
		FirstSeen: height,
		LastSeen:  height,
	}
	patronOrder = append(patronOrder, caller)
	return "Welcome to The Tavern, " + name + "! You are patron #" +
		strconv.Itoa(len(patronOrder)) + "."
}

// Order buys menu item itemID for the caller. The caller must be
// checked in and must send at least the effective price in ugnot with
// the call; any overpayment is refunded in the same transaction.
func Order(cur realm, itemID int) string {
	caller := requireUserCaller(cur)
	p := requirePatron(caller)
	if itemID < 0 || itemID >= len(menu) {
		panic("tavern: no menu item #" + strconv.Itoa(itemID))
	}
	item := menu[itemID]
	price := effectivePrice(itemID)

	sent := sentUgnot()
	if sent < price {
		panic("tavern: " + item.Name + " costs " + strconv.FormatInt(price, 10) +
			" ugnot, but only " + strconv.FormatInt(sent, 10) + " ugnot was sent")
	}
	if sent > price {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		refund := chain.NewCoins(chain.NewCoin("ugnot", sent-price))
		b.SendCoins(cur.Address(), caller, refund)
	}

	height := runtime.ChainHeight()
	p.Orders++
	p.Spent += price
	p.LastSeen = height
	itemSales[itemID]++
	totalOrders++
	ordersLog = append(ordersLog, OrderRecord{
		PatronName: p.Name,
		ItemName:   item.Name,
		Price:      price,
		Height:     height,
	})
	if len(ordersLog) > maxOrdersLog {
		ordersLog = ordersLog[len(ordersLog)-maxOrdersLog:]
	}
	return "One " + item.Name + " for " + p.Name + ", coming right up! " +
		"That is order #" + strconv.Itoa(totalOrders) + " served by The Tavern."
}

// LeaveTip records whatever ugnot the caller sent with the call as a
// tip in the tavern's tip jar.
func LeaveTip(cur realm) string {
	caller := requireUserCaller(cur)
	p := requirePatron(caller)
	sent := sentUgnot()
	if sent <= 0 {
		panic("tavern: a tip must send more than 0 ugnot")
	}
	p.Tipped += sent
	p.LastSeen = runtime.ChainHeight()
	tipJar += sent
	return "The keeper bows. " + p.Name + " left a tip of " +
		strconv.FormatInt(sent, 10) + " ugnot. The tip jar now holds " +
		strconv.FormatInt(tipJar, 10) + " ugnot."
}

// SignGuestbook leaves a short message in the tavern guestbook.
// Only checked-in patrons may sign.
func SignGuestbook(cur realm, message string) string {
	caller := cur.Previous().Address()
	p := requirePatron(caller)
	message = validateMessage(message)
	guestbook = append(guestbook, GuestEntry{
		PatronName: p.Name,
		Message:    message,
		Height:     runtime.ChainHeight(),
	})
	if len(guestbook) > maxGuestbook {
		guestbook = guestbook[len(guestbook)-maxGuestbook:]
	}
	return "Signed. Your words hang by the door for all to read."
}

// ---------------------------------------------------------------------------
// Read-only getters (callable via vm/qeval)
// ---------------------------------------------------------------------------

// PatronCount returns how many patrons have ever checked in.
func PatronCount() int { return len(patronOrder) }

// TotalOrders returns how many orders the tavern has served.
func TotalOrders() int { return totalOrders }

// TipJarTotal returns the all-time tips, in ugnot.
func TipJarTotal() int64 { return tipJar }

// MenuCount returns how many items are on the menu.
func MenuCount() int { return len(menu) }
