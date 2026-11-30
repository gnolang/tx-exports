// Package emberoak is the Ember & Oak Tavern — a small, complete,
// on-chain tavern realm for the Gno.land testnet (Onyx).
//
// What a visitor can do:
//   - Order from the menu (Order) — orders are recorded on-chain and
//     build up a per-patron tab in copper pieces.
//   - Leave a note on the guestbook (LeaveNote) — pinned to the tavern
//     wall for every later visitor to read in Render.
//   - Roll the tavern dice (RollDice) — a deterministic dice game seeded
//     by the block height and the tavern's own roll counter.
//   - Read everything back through Render: the home page, the menu,
//     the guestbook and the order ledger are all rendered as Markdown
//     by gnoweb.
//
// All menu data, dice mapping and bard verses live in the pure package
// gno.land/p/<deployer>/tavernmenu; this realm is the stateful half.
package emberoak

import (
	"strconv"
	"strings"

	"chain"
	"chain/runtime"

	"gno.land/p/g1p9t54d6hkczq0gav56mcx9v36sd52pl0rfvxm5/tavernmenu"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// order is one recorded order.
type order struct {
	Patron   address
	ItemName string
	Price    int64 // copper
	Height   int64
}

// note is one guestbook entry.
type note struct {
	Patron address
	Text   string
	Height int64
}

var (
	orders    []order
	notes     []note
	diceRolls int
	lastDice  int
	lastBard  string
)

// callerOf extracts the authenticated caller from the crossing frame.
// Per the interrealm spec, identity in a crossing function comes from
// cur.Previous() — the realm (or user) that was current when cur was
// minted — never from an address argument.
func callerOf(cur realm) address {
	return cur.Previous().Address()
}

// cleanNote makes user text safe for one Markdown line: no newlines, no
// table pipes, capped length (enforced by the caller check in LeaveNote).
func cleanNote(s string) string {
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "|", "/")
	return strings.TrimSpace(s)
}

// Order places an order for menu item itemID for the caller and returns
// a receipt line. The price is added to the caller's tab.
func Order(cur realm, itemID int) string {
	caller := callerOf(cur)
	it, ok := tavernmenu.GetItem(itemID)
	if !ok {
		panic("no such menu item: order by number from the menu (1-8)")
	}
	o := order{Patron: caller, ItemName: it.Name, Price: it.Price, Height: runtime.ChainHeight()}
	orders = append(orders, o)
	chain.Emit("Ordered",
		"patron", caller.String(),
		"item", it.Name,
		"price", strconv.FormatInt(it.Price, 10),
	)
	return "Ordered " + it.Name + " for " + strconv.FormatInt(it.Price, 10) +
		" copper. Your tab is now " + strconv.FormatInt(TabOf(caller.String()), 10) + " copper."
}

// LeaveNote pins a short note (1-140 bytes after trimming) to the
// guestbook wall under the caller's address.
func LeaveNote(cur realm, text string) string {
	caller := callerOf(cur)
	text = cleanNote(text)
	if text == "" {
		panic("a note cannot be empty")
	}
	if len(text) > 140 {
		panic("notes are capped at 140 characters — the wall is small")
	}
	notes = append(notes, note{Patron: caller, Text: text, Height: runtime.ChainHeight()})
	chain.Emit("NoteLeft",
		"patron", caller.String(),
		"note", text,
	)
	return "Your note is pinned to the guestbook wall."
}

// RollDice rolls the tavern dice for the caller. The face is derived
// deterministically from the block height mixed with the number of
// rolls so far, so consecutive rolls in one block still differ.
func RollDice(cur realm) int {
	caller := callerOf(cur)
	seed := runtime.ChainHeight() + int64(diceRolls)*7 + int64(len(orders))
	face := tavernmenu.DiceRoll(seed)
	diceRolls++
	lastDice = face
	lastBard = tavernmenu.BardLine(seed)
	chain.Emit("DiceRolled",
		"patron", caller.String(),
		"face", strconv.Itoa(face),
	)
	return face
}

// --- read-only views -------------------------------------------------

func OrderCount() int { return len(orders) }

func NoteCount() int { return len(notes) }

func DiceRollCount() int { return diceRolls }

// TabOf returns the total tab, in copper, owed by one patron address.
func TabOf(addr string) int64 {
	var total int64
	for _, o := range orders {
		if o.Patron.String() == addr {
			total += o.Price
		}
	}
	return total
}

// GuestCount counts distinct patrons who ordered or left a note.
func GuestCount() int {
	seen := map[string]bool{}
	for _, o := range orders {
		seen[o.Patron.String()] = true
	}
	for _, n := range notes {
		seen[n.Patron.String()] = true
	}
	return len(seen)
}

// --- rendering ---------------------------------------------------------

func Render(path string) string {
	switch path {
	case "menu":
		return renderMenu()
	case "guestbook":
		return renderGuestbook()
	case "orders":
		return renderOrders()
	default:
		return renderHome()
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Ember & Oak Tavern\n\n")
	b.WriteString("Welcome, traveller. A small tavern that lives entirely on-chain — " +
		"every order, guestbook note and dice roll below is real realm state on the Gno.land testnet.\n\n")
	b.WriteString("> *\"" + tavernmenu.BardLine(runtime.ChainHeight()) + "\"* — the bard, tonight\n\n")
	b.WriteString("## Tonight at the tavern\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Guests served | " + strconv.Itoa(GuestCount()) + " |\n")
	b.WriteString("| Orders taken | " + strconv.Itoa(OrderCount()) + " |\n")
	b.WriteString("| Guestbook notes | " + strconv.Itoa(NoteCount()) + " |\n")
	b.WriteString("| Dice rolled | " + strconv.Itoa(DiceRollCount()) + " |\n")
	if diceRolls > 0 {
		b.WriteString("| Last dice roll | " + strconv.Itoa(lastDice) + " — " + tavernmenu.DiceVerdict(lastDice) + " |\n")
	}
	b.WriteString("\n## Do something\n\n")
	b.WriteString("- **Order(itemID)** — order from the [menu](/r/g1p9t54d6hkczq0gav56mcx9v36sd52pl0rfvxm5/emberoak:menu) by its number (1-8).\n")
	b.WriteString("- **LeaveNote(text)** — pin a note (max 140 chars) to the [guestbook](/r/g1p9t54d6hkczq0gav56mcx9v36sd52pl0rfvxm5/emberoak:guestbook).\n")
	b.WriteString("- **RollDice()** — roll the tavern dice and hear the verdict.\n")
	b.WriteString("- See the full [order ledger](/r/g1p9t54d6hkczq0gav56mcx9v36sd52pl0rfvxm5/emberoak:orders).\n")
	b.WriteString("\nUse the **Actions** tab above (or `gnokey maketx call`) to call a function — see the project README for copy-paste commands.\n")
	return b.String()
}

func renderMenu() string {
	return "# Menu — Ember & Oak Tavern\n\n" +
		"Prices are in copper pieces, the tavern's unit of account. Order with `Order(itemID)`.\n\n" +
		tavernmenu.FormatMenu() +
		"\n[Back to the tavern](/r/g1p9t54d6hkczq0gav56mcx9v36sd52pl0rfvxm5/emberoak)\n"
}

func renderGuestbook() string {
	var b strings.Builder
	b.WriteString("# Guestbook — Ember & Oak Tavern\n\n")
	if len(notes) == 0 {
		b.WriteString("The wall is blank. Be the first to `LeaveNote(text)`.\n")
		return b.String()
	}
	// newest first
	for i := len(notes) - 1; i >= 0; i-- {
		n := notes[i]
		b.WriteString("- **" + n.Patron.String() + "** (block " + strconv.FormatInt(n.Height, 10) + "): " + sanitize.InlineText(n.Text) + "\n")
	}
	b.WriteString("\n[Back to the tavern](/r/g1p9t54d6hkczq0gav56mcx9v36sd52pl0rfvxm5/emberoak)\n")
	return b.String()
}

func renderOrders() string {
	var b strings.Builder
	b.WriteString("# Order ledger — Ember & Oak Tavern\n\n")
	if len(orders) == 0 {
		b.WriteString("No orders yet. The kitchen is listening: `Order(1)` is an Ember Ale.\n")
		return b.String()
	}
	b.WriteString("| # | Patron | Item | Price (copper) | Block |\n")
	b.WriteString("|---|--------|------|----------------|-------|\n")
	for i, o := range orders {
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + o.Patron.String() + " | " + o.ItemName +
			" | " + strconv.FormatInt(o.Price, 10) + " | " + strconv.FormatInt(o.Height, 10) + " |\n")
	}
	b.WriteString("\n[Back to the tavern](/r/g1p9t54d6hkczq0gav56mcx9v36sd52pl0rfvxm5/emberoak)\n")
	return b.String()
}
