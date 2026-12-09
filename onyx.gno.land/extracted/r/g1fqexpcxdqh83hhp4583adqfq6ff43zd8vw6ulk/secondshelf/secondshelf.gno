// Package secondshelf is a surplus-food rescue board for Gno.land.
//
// A stall, bakery, or household posts food that would otherwise be thrown
// away, with a pickup area and an expiry window. A neighbour claims it
// (exactly one claimer, enforced on-chain), picks it up, and the poster
// confirms the handover. Expired listings can no longer be claimed, so the
// board never sends anyone after food that is already past its window.
//
// No coins move through this realm. It is a coordination ledger: who posted
// what, who claimed it, and whether the rescue actually happened.
package secondshelf

import (
	"strconv"
	"strings"
	"time"
)

type Item struct {
	ID        int64
	Name      string
	Quantity  string
	Area      string
	Poster    address
	Claimer   address
	PostedAt  int64  // unix seconds
	ExpiresAt int64  // unix seconds
	Status    string // open, claimed, collected, cancelled
}

var (
	items     []*Item
	nextID    int64 = 1
	rescued   int64
	posted    int64
	cancelled int64
)

const (
	maxNameLen     = 80
	maxQuantityLen = 40
	maxAreaLen     = 60
	maxHoursValid  = 72
)

// PostItem lists surplus food for pickup. hoursValid is the rescue window
// (1-72 hours); after it passes the listing is expired and unclaimable.
func PostItem(cur realm, name, quantity, area string, hoursValid int64) int64 {
	caller := mustUser(cur)
	name = clean(name)
	quantity = clean(quantity)
	area = clean(area)
	if name == "" || len(name) > maxNameLen {
		panic("name must be 1-80 characters")
	}
	if quantity == "" || len(quantity) > maxQuantityLen {
		panic("quantity must be 1-40 characters")
	}
	if area == "" || len(area) > maxAreaLen {
		panic("pickup area must be 1-60 characters")
	}
	if hoursValid < 1 || hoursValid > maxHoursValid {
		panic("hoursValid must be between 1 and 72")
	}
	now := time.Now().Unix()
	it := &Item{
		ID:        nextID,
		Name:      name,
		Quantity:  quantity,
		Area:      area,
		Poster:    caller,
		PostedAt:  now,
		ExpiresAt: now + hoursValid*3600,
		Status:    "open",
	}
	nextID++
	posted++
	items = append(items, it)
	return it.ID
}

// ClaimItem reserves an open listing for the caller. One claimer only:
// the first claim wins and later claims panic.
func ClaimItem(cur realm, id int64) {
	caller := mustUser(cur)
	it := mustItem(id)
	if it.Status != "open" {
		panic("item is not open")
	}
	if expired(it) {
		panic("item has expired")
	}
	if caller == it.Poster {
		panic("poster cannot claim their own item")
	}
	it.Claimer = caller
	it.Status = "claimed"
}

// ReleaseClaim lets the claimer give the listing back before pickup.
func ReleaseClaim(cur realm, id int64) {
	caller := mustUser(cur)
	it := mustItem(id)
	if it.Status != "claimed" || it.Claimer != caller {
		panic("only the claimer can release this claim")
	}
	it.Claimer = address("")
	it.Status = "open"
}

// ConfirmPickup is called by the poster once the food changed hands.
func ConfirmPickup(cur realm, id int64) {
	caller := mustUser(cur)
	it := mustItem(id)
	if it.Poster != caller {
		panic("only the poster can confirm pickup")
	}
	if it.Status != "claimed" {
		panic("item is not claimed")
	}
	it.Status = "collected"
	rescued++
}

// CancelItem withdraws a listing that is still open or claimed.
func CancelItem(cur realm, id int64) {
	caller := mustUser(cur)
	it := mustItem(id)
	if it.Poster != caller {
		panic("only the poster can cancel")
	}
	if it.Status != "open" && it.Status != "claimed" {
		panic("item can no longer be cancelled")
	}
	it.Status = "cancelled"
	cancelled++
}

// GetItem returns a machine-readable summary of one listing.
func GetItem(id int64) string {
	it := find(id)
	if it == nil {
		return "not found"
	}
	return "id=" + strconv.FormatInt(it.ID, 10) +
		" status=" + displayStatus(it) +
		" name=" + it.Name +
		" quantity=" + it.Quantity +
		" area=" + it.Area +
		" poster=" + it.Poster.String() +
		" claimer=" + it.Claimer.String() +
		" expiresAt=" + strconv.FormatInt(it.ExpiresAt, 10)
}

// Stats returns board totals.
func Stats() string {
	open := int64(0)
	for _, it := range items {
		if displayStatus(it) == "open" {
			open++
		}
	}
	return "posted=" + strconv.FormatInt(posted, 10) +
		" open=" + strconv.FormatInt(open, 10) +
		" rescued=" + strconv.FormatInt(rescued, 10) +
		" cancelled=" + strconv.FormatInt(cancelled, 10)
}

// Render serves the board on gnoweb: "" lists listings newest first,
// "item/<id>" shows one listing.
func Render(path string) string {
	if strings.HasPrefix(path, "item/") {
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "item/"), 10, 64)
		if err != nil {
			return "# SecondShelf\n\nUnknown listing.\n"
		}
		it := find(id)
		if it == nil {
			return "# SecondShelf\n\nListing not found.\n"
		}
		return "# " + it.Name + "\n\n" + itemLine(it) + "\n"
	}
	var b strings.Builder
	b.WriteString("# SecondShelf — surplus food rescue board\n\n")
	b.WriteString("Food that would be thrown away, claimed by a neighbour instead. ")
	b.WriteString("Post with `PostItem`, reserve with `ClaimItem`, poster confirms with `ConfirmPickup`.\n\n")
	b.WriteString("**" + Stats() + "**\n\n")
	if len(items) == 0 {
		b.WriteString("No listings yet. Be the first to rescue a shelf.\n")
		return b.String()
	}
	for i := len(items) - 1; i >= 0; i-- {
		b.WriteString("- " + itemLine(items[i]) + "\n")
	}
	return b.String()
}

func itemLine(it *Item) string {
	line := "#" + strconv.FormatInt(it.ID, 10) + " **" + it.Name + "** (" + it.Quantity + ") — " +
		it.Area + " — status: " + displayStatus(it) +
		" — expires " + time.Unix(it.ExpiresAt, 0).UTC().Format("2006-01-02 15:04 UTC") +
		" — poster `" + it.Poster.String() + "`"
	if it.Claimer != address("") {
		line += " — claimer `" + it.Claimer.String() + "`"
	}
	return line
}

func displayStatus(it *Item) string {
	if (it.Status == "open" || it.Status == "claimed") && expired(it) {
		return "expired"
	}
	return it.Status
}

func expired(it *Item) bool {
	return time.Now().Unix() > it.ExpiresAt
}

func find(id int64) *Item {
	for _, it := range items {
		if it.ID == id {
			return it
		}
	}
	return nil
}

func mustItem(id int64) *Item {
	it := find(id)
	if it == nil {
		panic("item not found")
	}
	return it
}

func mustUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("must be called directly by a wallet")
	}
	return prev.Address()
}

// clean strips markdown-breaking characters from user text.
func clean(s string) string {
	s = strings.TrimSpace(s)
	replacer := strings.NewReplacer(
		"\n", " ", "\r", " ", "|", "/", "#", "", "<", "", ">", "",
		"[", "(", "]", ")", "`", "'", "*", "",
	)
	return strings.TrimSpace(replacer.Replace(s))
}
