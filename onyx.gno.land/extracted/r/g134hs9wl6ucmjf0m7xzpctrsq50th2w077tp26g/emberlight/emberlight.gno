// Package emberlight is the Emberlight Tavern: an on-chain tavern where
// travellers check in under a trail name, order from the hearth menu, leave
// notes on the board by the fire, and raise toasts to fellow guests.
//
// All state lives in this realm. The Render function is the tavern door:
// gnoweb turns it into the tavern's public page.
package emberlight

import (
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// ---------------------------------------------------------------------------
// Menu
// ---------------------------------------------------------------------------

// MenuItem is one line of the tavern menu. Prices are in "coppers", the
// tavern's purely on-paper unit of account for tabs: no tokens move, the
// ledger is the game.
type MenuItem struct {
	Name  string
	Price int // coppers
	Blurb string
}

var menu = []MenuItem{
	{"Honey Mead", 12, "brewed with heather honey, served warm"},
	{"Ember Ale", 8, "dark, smoky, the house standard"},
	{"Mushroom Stew", 15, "forest mushrooms, root vegetables, thyme"},
	{"Hearth Bread & Cheese", 6, "baked at dawn, sharp cave cheese"},
	{"Berry Tart", 9, "bilberries under a lattice crust"},
}

func menuPrice(item string) (int, bool) {
	for _, m := range menu {
		if m.Name == item {
			return m.Price, true
		}
	}
	return 0, false
}

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------

// Guest is one checked-in traveller.
type Guest struct {
	Name   string
	Addr   address
	Toasts int // toasts received from other guests
	Tab    int // coppers currently on the guest's tab
	Orders int // lifetime orders placed
}

// Note is one message pinned to the hearth board.
type Note struct {
	AuthorName string
	Author     address
	Text       string
	At         time.Time
}

var (
	guests     = map[address]*Guest{}
	guestOrder []address // check-in order, for a stable Render
	nameIndex  = map[string]address{}
	notes      []*Note
	orderCount = map[string]int{}
	toastCount int // total toasts ever raised
)

const (
	maxNameLen = 24
	maxNoteLen = 280
	boardShown = 10 // notes shown on the board, newest last
)

// ---------------------------------------------------------------------------
// Actions (crossing functions, callable via gnokey / gnoweb Actions tab)
//
// Caller identity always comes from cur.Previous(): the realm that was
// current when this call crossed into the tavern (for a visitor's
// transaction, that is the visitor's own user realm).
// ---------------------------------------------------------------------------

// CheckIn registers the caller under a unique trail name. Checking in again
// with a new name renames the guest (the old name is freed).
func CheckIn(cur realm, name string) error {
	name = strings.TrimSpace(name)
	if name == "" {
		return errors.New("a trail name is required")
	}
	if len(name) > maxNameLen {
		return errors.New("trail name too long (max " + strconv.Itoa(maxNameLen) + " characters)")
	}
	me := cur.Previous().Address()
	if owner, taken := nameIndex[name]; taken && owner != me {
		return errors.New("that trail name is already taken by another guest")
	}
	if g, ok := guests[me]; ok {
		// Rename: free the old name, keep toasts, tab and orders.
		delete(nameIndex, g.Name)
		g.Name = name
		nameIndex[name] = me
		return nil
	}
	guests[me] = &Guest{Name: name, Addr: me}
	guestOrder = append(guestOrder, me)
	nameIndex[name] = me
	return nil
}

// Order places an order for a menu item and puts its price on the caller's
// tab. The caller must be checked in first.
func Order(cur realm, item string) error {
	me := cur.Previous().Address()
	g, ok := guests[me]
	if !ok {
		return errors.New("check in at the tavern first (call CheckIn)")
	}
	price, onMenu := menuPrice(item)
	if !onMenu {
		return errors.New("that is not on tonight's menu")
	}
	orderCount[item]++
	g.Tab += price
	g.Orders++
	return nil
}

// LeaveNote pins a note to the hearth board. Guests sign with their trail
// name; travellers who never checked in sign as passing strangers.
func LeaveNote(cur realm, text string) error {
	text = strings.TrimSpace(text)
	if text == "" {
		return errors.New("a note cannot be empty")
	}
	if len(text) > maxNoteLen {
		return errors.New("note too long (max " + strconv.Itoa(maxNoteLen) + " characters)")
	}
	me := cur.Previous().Address()
	name := "A Passing Stranger"
	if g, ok := guests[me]; ok {
		name = g.Name
	}
	notes = append(notes, &Note{
		AuthorName: name,
		Author:     me,
		Text:       text,
		At:         time.Now(),
	})
	return nil
}

// RaiseToast raises a mug to another guest, by trail name. A guest cannot
// toast themselves.
func RaiseToast(cur realm, guestName string) error {
	me := cur.Previous().Address()
	target, ok := nameIndex[strings.TrimSpace(guestName)]
	if !ok {
		return errors.New("no guest by that trail name")
	}
	if target == me {
		return errors.New("one does not toast oneself at the Emberlight")
	}
	guests[target].Toasts++
	toastCount++
	return nil
}

// ---------------------------------------------------------------------------
// Queries (read-only helpers, also used by Render)
// ---------------------------------------------------------------------------

// GuestCount returns how many guests have ever checked in.
func GuestCount() int { return len(guestOrder) }

// NoteCount returns how many notes are pinned to the board.
func NoteCount() int { return len(notes) }

// TabOf returns the tab in coppers for the given address, or -1 if the
// address has never checked in. The address is passed as a string for easy
// querying.
func TabOf(addr string) int {
	if g, ok := guests[address(addr)]; ok {
		return g.Tab
	}
	return -1
}

// ---------------------------------------------------------------------------
// Render
//
// Guest names and note texts are visitor-supplied, so they are passed
// through sanitize.InlineText before they reach the page: a name is a
// name, not a markdown payload.
// ---------------------------------------------------------------------------

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func renderMenu() string {
	out := "## Tonight's Menu\n\n"
	out += "| Item | Price (coppers) | Notes | Ordered |\n"
	out += "| --- | --- | --- | --- |\n"
	for _, m := range menu {
		out += ufmt.Sprintf("| %s | %d | %s | %d |\n", m.Name, m.Price, m.Blurb, orderCount[m.Name])
	}
	return out + "\n"
}

func renderGuests() string {
	out := "## Guest Ledger\n\n"
	if len(guestOrder) == 0 {
		return out + "No guests yet. The fire is lit and the first chair is waiting.\n\n"
	}
	out += "| Guest | Address | Toasts received | Orders | Tab (coppers) |\n"
	out += "| --- | --- | --- | --- | --- |\n"
	for _, addr := range guestOrder {
		g := guests[addr]
		out += ufmt.Sprintf("| %s | %s | %d | %d | %d |\n",
			sanitize.InlineText(g.Name), shortAddr(g.Addr), g.Toasts, g.Orders, g.Tab)
	}
	return out + "\n"
}

func renderBoard() string {
	out := "## The Hearth Board\n\n"
	if len(notes) == 0 {
		return out + "The board is bare. Pin the first note.\n\n"
	}
	from := 0
	if len(notes) > boardShown {
		from = len(notes) - boardShown
		out += ufmt.Sprintf("_Showing the latest %d of %d notes._\n\n", boardShown, len(notes))
	}
	for _, n := range notes[from:] {
		out += ufmt.Sprintf("> %s\n>\n> — %s, %s\n\n",
			sanitize.InlineText(n.Text), sanitize.InlineText(n.AuthorName),
			n.At.Format("02 Jan 2006, 15:04"))
	}
	return out
}

// Render is the tavern's public face. Subpaths: "menu", "guests", "board".
func Render(path string) string {
	switch path {
	case "menu":
		return "# Emberlight Tavern — Menu\n\n" + renderMenu()
	case "guests":
		return "# Emberlight Tavern — Guests\n\n" + renderGuests()
	case "board":
		return "# Emberlight Tavern — Hearth Board\n\n" + renderBoard()
	}

	out := "# The Emberlight Tavern\n\n"
	out += "A small tavern at the edge of the chain, kept on-chain. The fire is " +
		"lit, the ledger is public, and every traveller is welcome.\n\n"
	out += ufmt.Sprintf("**Guests checked in:** %d · **Notes on the board:** %d · **Toasts raised:** %d\n\n",
		len(guestOrder), len(notes), toastCount)
	out += renderMenu()
	out += renderGuests()
	out += renderBoard()
	out += "## How to Take Part\n\n"
	out += "From the **Actions** tab of this page (or with `gnokey maketx call`):\n\n"
	out += "1. `CheckIn(\"YourTrailName\")` — claim a unique trail name.\n"
	out += "2. `Order(\"Honey Mead\")` — order anything on the menu; the price lands on your tab.\n"
	out += "3. `LeaveNote(\"...\")` — pin a note to the hearth board.\n"
	out += "4. `RaiseToast(\"SomeGuest\")` — raise a mug to a fellow guest.\n"
	return out
}
