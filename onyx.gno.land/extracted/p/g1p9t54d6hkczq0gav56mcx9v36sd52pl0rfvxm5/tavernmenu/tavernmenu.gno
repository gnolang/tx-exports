// Package tavernmenu is the pure, stateless logic library behind the
// Ember & Oak Tavern realm.
//
// It owns everything that does not need chain state:
//   - the tavern menu (items, prices in copper pieces, descriptions),
//   - the deterministic dice used by the tavern dice game,
//   - the bard's rotating verses,
//   - small arithmetic helpers (tabs and tips).
//
// Prices are denominated in "copper" — an in-tavern unit of account kept
// by the realm. No coins move through this package; it is pure logic and
// can be reused by any other realm that wants a tavern menu.
package tavernmenu

import (
	"strconv"
	"strings"
)

// Item is a single entry on the tavern menu.
type Item struct {
	ID          int
	Name        string
	Price       int64 // copper pieces
	Description string
}

var menu = []Item{
	{ID: 1, Name: "Ember Ale", Price: 12, Description: "Dark ale served warm, with a whisper of smoked malt."},
	{ID: 2, Name: "Oak-Barrel Mead", Price: 18, Description: "Honey mead rested in oak until it sings."},
	{ID: 3, Name: "Gnome Garden Salad", Price: 9, Description: "Greens, radish and herbs from the garden behind the tavern."},
	{ID: 4, Name: "Hearth Mushroom Stew", Price: 15, Description: "Slow stew of forest mushrooms, potato and thyme."},
	{ID: 5, Name: "Traveller's Pie", Price: 21, Description: "A hand pie stuffed with beef, root vegetables and gravy."},
	{ID: 6, Name: "Moonberry Tart", Price: 11, Description: "Tart berries on a buttery crust, best after midnight."},
	{ID: 7, Name: "Bard's Breakfast", Price: 25, Description: "Eggs, bacon, beans and toast — served at any hour, like all good songs."},
	{ID: 8, Name: "Well Water", Price: 0, Description: "Cold, clear and free. The tavern never charges for water."},
}

// Count returns how many items are on the menu.
func Count() int { return len(menu) }

// GetItem returns the menu item with the given ID.
func GetItem(id int) (Item, bool) {
	for _, it := range menu {
		if it.ID == id {
			return it, true
		}
	}
	return Item{}, false
}

// Items returns a copy of the full menu, in menu order.
func Items() []Item {
	out := make([]Item, len(menu))
	copy(out, menu)
	return out
}

// FormatMenu renders the menu as Markdown lines for a realm's Render.
func FormatMenu() string {
	var b strings.Builder
	b.WriteString("| # | Item | Price (copper) | Description |\n")
	b.WriteString("|---|------|----------------|-------------|\n")
	for _, it := range menu {
		b.WriteString("| ")
		b.WriteString(strconv.Itoa(it.ID))
		b.WriteString(" | ")
		b.WriteString(it.Name)
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(it.Price, 10))
		b.WriteString(" | ")
		b.WriteString(it.Description)
		b.WriteString(" |\n")
	}
	return b.String()
}

// DiceRoll maps any seed to a fair-looking die face, 1-6.
// There is no true randomness on-chain, so the realm seeds this with the
// block height mixed with its own roll counter; the mapping itself is
// pure and fully tested here.
func DiceRoll(seed int64) int {
	r := seed % 6
	if r < 0 {
		r += 6
	}
	return int(r) + 1
}

// DiceVerdict is the tavern keeper's comment on a roll.
func DiceVerdict(face int) string {
	switch face {
	case 6:
		return "A six! The whole tavern cheers — your next ale is half price in spirit."
	case 5:
		return "Five — a strong roll. The bard nods approvingly."
	case 4:
		return "Four — respectable. The dice like you, a little."
	case 3:
		return "Three — the dice shrug."
	case 2:
		return "Two — the gnome in the corner snickers."
	case 1:
		return "One! The dice demand a song as payment."
	default:
		return "That is not a die face this tavern recognises."
	}
}

var bardLines = []string{
	"The road is long, the fire is warm, sit down and stay a while.",
	"Every traveller carries two stories: the one they tell, and the true one.",
	"Heroes are just guests who stayed for one more round.",
	"The oak remembers every name carved beneath its boughs.",
	"Sing low when the moon is thin; sing loud when the ale is thick.",
	"A tavern is a kingdom where every chair is a throne.",
}

// BardLine picks a bard verse deterministically from a seed.
func BardLine(seed int64) string {
	r := seed % int64(len(bardLines))
	if r < 0 {
		r += int64(len(bardLines))
	}
	return bardLines[r]
}

// BardLineCount returns how many verses the bard knows.
func BardLineCount() int { return len(bardLines) }

// SuggestedTip is a fair 10% tip on a tab, rounded down, minimum 0.
func SuggestedTip(tab int64) int64 {
	if tab <= 0 {
		return 0
	}
	return tab / 10
}
