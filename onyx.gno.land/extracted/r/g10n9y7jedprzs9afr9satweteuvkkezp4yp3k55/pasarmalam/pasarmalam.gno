// Package pasarmalam is an on-chain night-market (pasar malam) for Gno.land.
//
// Street-food vendors open a stall, publish a menu with prices, and take
// orders into a public queue. Customers place orders, vendors mark them
// served, and customers rate the stall with stars after being served.
// Everything — stalls, menus, the order queue, and reputation — lives in
// realm state and renders as a browsable page in gnoweb. No payments move
// through the realm: prices are quoted in GNOT for display, settlement
// happens off-chain at the stall, exactly like a real night market.
//
// Identity: every mutating call must come directly from a user account
// (cur.Previous().IsUserCall()), so no intermediary realm can open stalls,
// place orders, or rate on someone else's behalf.
package pasarmalam

import (
	"strconv"
	"strings"

	"chain/runtime"
)

const (
	maxNameLen  = 48
	maxDishLen  = 48
	maxMenuSize = 24
	maxQty      = 99
)

// Stall is one vendor's night-market stall.
type Stall struct {
	ID        int
	Owner     address
	Name      string
	Menu      []Dish
	Stars     int // total stars received
	Ratings   int // number of ratings
	Served    int // orders completed
	Open      bool
	CreatedAt int64 // block height
}

// Dish is one menu item. Price is quoted in ugnot for display only.
type Dish struct {
	Name  string
	Price int64
}

// Order is one customer's order in a stall's queue.
type Order struct {
	ID       int
	StallID  int
	Customer address
	Dish     string
	Qty      int
	Served   bool
	Rated    bool
	Height   int64
}

var (
	stalls []*Stall
	orders []*Order
)

// caller returns the signing user, rejecting realm-mediated calls.
func caller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("pasarmalam: call must come directly from a user account")
	}
	return cur.Previous().Address()
}

func clean(s string, max int) string {
	s = strings.TrimSpace(s)
	if s == "" {
		panic("pasarmalam: empty text")
	}
	if len([]rune(s)) > max {
		panic("pasarmalam: text too long")
	}
	for _, r := range s {
		if r == '\n' || r == '\r' || r == '|' || r == '`' || r == '<' || r == '>' {
			panic("pasarmalam: character not allowed")
		}
	}
	return s
}

func getStall(id int) *Stall {
	if id < 0 || id >= len(stalls) {
		panic("pasarmalam: no such stall")
	}
	return stalls[id]
}

func getOrder(id int) *Order {
	if id < 0 || id >= len(orders) {
		panic("pasarmalam: no such order")
	}
	return orders[id]
}

// OpenStall registers a new stall owned by the caller and returns its ID.
func OpenStall(cur realm, name string) int {
	owner := caller(cur)
	s := &Stall{
		ID:        len(stalls),
		Owner:     owner,
		Name:      clean(name, maxNameLen),
		Open:      true,
		CreatedAt: runtime.ChainHeight(),
	}
	stalls = append(stalls, s)
	return s.ID
}

// AddDish adds a menu item to a stall the caller owns. Price in ugnot.
func AddDish(cur realm, stallID int, dish string, priceUgnot int64) {
	s := getStall(stallID)
	if caller(cur) != s.Owner {
		panic("pasarmalam: only the stall owner can edit the menu")
	}
	if priceUgnot < 0 {
		panic("pasarmalam: price cannot be negative")
	}
	if len(s.Menu) >= maxMenuSize {
		panic("pasarmalam: menu is full")
	}
	s.Menu = append(s.Menu, Dish{Name: clean(dish, maxDishLen), Price: priceUgnot})
}

// SetOpen opens or closes a stall for new orders. Owner only.
func SetOpen(cur realm, stallID int, open bool) {
	s := getStall(stallID)
	if caller(cur) != s.Owner {
		panic("pasarmalam: only the stall owner can open or close it")
	}
	s.Open = open
}

// PlaceOrder queues an order for a dish on the stall's menu.
// Returns the order ID, which is also the queue ticket number.
func PlaceOrder(cur realm, stallID int, dish string, qty int) int {
	customer := caller(cur)
	s := getStall(stallID)
	if !s.Open {
		panic("pasarmalam: stall is closed")
	}
	if qty < 1 || qty > maxQty {
		panic("pasarmalam: quantity out of range")
	}
	found := false
	for _, d := range s.Menu {
		if d.Name == dish {
			found = true
			break
		}
	}
	if !found {
		panic("pasarmalam: dish is not on the menu")
	}
	o := &Order{
		ID:       len(orders),
		StallID:  stallID,
		Customer: customer,
		Dish:     dish,
		Qty:      qty,
		Height:   runtime.ChainHeight(),
	}
	orders = append(orders, o)
	return o.ID
}

// ServeOrder marks an order served. Only the stall owner can serve.
func ServeOrder(cur realm, orderID int) {
	o := getOrder(orderID)
	s := getStall(o.StallID)
	if caller(cur) != s.Owner {
		panic("pasarmalam: only the stall owner can serve orders")
	}
	if o.Served {
		panic("pasarmalam: order already served")
	}
	o.Served = true
	s.Served++
}

// RateStall lets the customer of a served order rate the stall 1-5 stars.
// Each order can be rated once, so reputation tracks real served orders.
func RateStall(cur realm, orderID int, stars int) {
	o := getOrder(orderID)
	if caller(cur) != o.Customer {
		panic("pasarmalam: only the customer can rate this order")
	}
	if !o.Served {
		panic("pasarmalam: order not served yet")
	}
	if o.Rated {
		panic("pasarmalam: order already rated")
	}
	if stars < 1 || stars > 5 {
		panic("pasarmalam: stars must be 1-5")
	}
	o.Rated = true
	s := getStall(o.StallID)
	s.Stars += stars
	s.Ratings++
}

// StallCount returns how many stalls have ever opened.
func StallCount() int { return len(stalls) }

// OrderCount returns how many orders have ever been placed.
func OrderCount() int { return len(orders) }

// QueueLength returns unserved orders waiting at a stall.
func QueueLength(stallID int) int {
	getStall(stallID)
	n := 0
	for _, o := range orders {
		if o.StallID == stallID && !o.Served {
			n++
		}
	}
	return n
}

func formatGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func starLine(s *Stall) string {
	if s.Ratings == 0 {
		return "no ratings yet"
	}
	// average x10, integer math
	avg10 := s.Stars * 10 / s.Ratings
	return strconv.Itoa(avg10/10) + "." + strconv.Itoa(avg10%10) + " stars (" +
		strconv.Itoa(s.Ratings) + " ratings, " + strconv.Itoa(s.Served) + " served)"
}

// Render is the realm's gnoweb page: the market square, or one stall
// at path "stall/<id>".
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) == 2 && parts[0] == "stall" {
		id, err := strconv.Atoi(parts[1])
		if err == nil && id >= 0 && id < len(stalls) {
			return renderStall(stalls[id])
		}
	}
	return renderMarket()
}

func renderMarket() string {
	var sb strings.Builder
	sb.WriteString("# Pasar Malam\n\n")
	sb.WriteString("An on-chain night market. Vendors open a stall and publish a menu; ")
	sb.WriteString("customers queue orders and rate stalls with stars after being served.\n\n")
	if len(stalls) == 0 {
		sb.WriteString("No stalls yet. Be the first: call `OpenStall` from the Actions tab.\n")
		return sb.String()
	}
	sb.WriteString("| Stall | Status | Menu items | Queue | Reputation |\n")
	sb.WriteString("|---|---|---|---|---|\n")
	for _, s := range stalls {
		status := "closed"
		if s.Open {
			status = "open"
		}
		sb.WriteString("| [" + s.Name + "](stall/" + strconv.Itoa(s.ID) + ") | " + status +
			" | " + strconv.Itoa(len(s.Menu)) +
			" | " + strconv.Itoa(QueueLength(s.ID)) +
			" | " + starLine(s) + " |\n")
	}
	sb.WriteString("\nTotal orders placed: " + strconv.Itoa(len(orders)) + "\n")
	return sb.String()
}

func renderStall(s *Stall) string {
	var sb strings.Builder
	sb.WriteString("# " + s.Name + "\n\n")
	status := "closed"
	if s.Open {
		status = "open"
	}
	sb.WriteString("Status: **" + status + "** · Owner: `" + string(s.Owner) + "` · " + starLine(s) + "\n\n")
	sb.WriteString("## Menu\n\n")
	if len(s.Menu) == 0 {
		sb.WriteString("Menu is empty. The owner can add dishes with `AddDish`.\n\n")
	} else {
		sb.WriteString("| Dish | Price |\n|---|---|\n")
		for _, d := range s.Menu {
			sb.WriteString("| " + d.Name + " | " + formatGNOT(d.Price) + " |\n")
		}
		sb.WriteString("\nOrder with `PlaceOrder(stallID=" + strconv.Itoa(s.ID) + ", dish, qty)` from the Actions tab.\n\n")
	}
	sb.WriteString("## Queue\n\n")
	waiting := 0
	for _, o := range orders {
		if o.StallID == s.ID && !o.Served {
			sb.WriteString("- Ticket #" + strconv.Itoa(o.ID) + ": " + strconv.Itoa(o.Qty) +
				" x " + o.Dish + " for `" + string(o.Customer) + "`\n")
			waiting++
		}
	}
	if waiting == 0 {
		sb.WriteString("No one waiting. The grill is free.\n")
	}
	sb.WriteString("\n[Back to the market](../)\n")
	return sb.String()
}
