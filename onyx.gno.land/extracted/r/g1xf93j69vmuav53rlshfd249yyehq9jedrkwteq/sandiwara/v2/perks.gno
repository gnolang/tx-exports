package sandiwara

// This file holds the entitlements EXP buys: a card back and a seat title. Both
// are purely visual. Neither changes a rule, a payout, or a deadline — the point
// of the EXP economy is something to want that is not money.

import (
	"chain"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// DefaultCardBack is the card back every seat starts with.
const DefaultCardBack = "woven"

// cardBackStyles is the allowlist of card-back designs. An allowlist, not a
// free-form string: the style reaches an SVG element and must be one of a
// fixed set of drawings, never attacker-chosen markup.
var cardBackStyles = []string{DefaultCardBack, "stars", "flame"}

// Cosmetic is what EXP buys a player: a card back and a seat title. Both are
// purely visual. Neither changes a rule, a payout, or a deadline.
type Cosmetic struct {
	CardBack string
	Title    string
}

var (
	// cosmetics maps a player address to the look they have unlocked.
	cosmetics *avl.Tree
)

// cosmeticTree lazily creates the cosmetics store.
func cosmeticTree() *avl.Tree {
	if cosmetics == nil {
		cosmetics = avl.NewTree()
	}
	return cosmetics
}

// cosmeticOf returns the look a player has chosen, or the default.
//
// Like EXP, this is a read path and must not create the store: Render runs as a
// query, so a lazy init here would be a write inside a query.
func cosmeticOf(addr address) Cosmetic {
	return cosmeticOfKey(addr.String())
}

// cosmeticOfKey is cosmeticOf for a key that is already an address string, so
// the leaderboard can look a row up without converting back and forth.
func cosmeticOfKey(key string) Cosmetic {
	c := Cosmetic{CardBack: DefaultCardBack}
	if cosmetics == nil {
		return c
	}
	v := cosmetics.Get(key)
	if v == nil {
		return c
	}
	stored := v.(Cosmetic)
	if stored.CardBack != "" {
		c.CardBack = stored.CardBack
	}
	c.Title = stored.Title
	return c
}

// SetCardBack lets a player with enough EXP pick a card back.
//
// This is the whole point of the EXP economy: something to want that is not
// money. It changes no rule and pays nothing.
func SetCardBack(cur realm, style string) {
	addr := cur.Previous().Address()
	if EXP(addr) < EXPNeededCardBack {
		panic("sandiwara: a card back needs " + ufmt.Sprintf("%d", EXPNeededCardBack) + " EXP")
	}
	if !isCardBack(style) {
		panic("sandiwara: no such card back")
	}
	c := cosmeticOf(addr)
	c.CardBack = style
	cosmeticTree().Set(addr.String(), c)

	chain.Emit("CardBackSet", "player", addr.String(), "style", style)
}

// SetTitle lets a player with enough EXP set the name shown on their seat.
//
// The title is user text that reaches an SVG <text> element and a markdown
// table, so it is restricted to a small, boring charset at the point of entry
// as well as escaped at the point of rendering. Two independent guards, because
// the renderer must stay safe even if a future path forgets this one.
func SetTitle(cur realm, title string) {
	addr := cur.Previous().Address()
	if EXP(addr) < EXPNeededTitle {
		panic("sandiwara: a title needs " + ufmt.Sprintf("%d", EXPNeededTitle) + " EXP")
	}
	if !validTitle(title) {
		panic("sandiwara: a title must be 1-16 letters, digits, spaces, - or _")
	}
	c := cosmeticOf(addr)
	c.Title = title
	cosmeticTree().Set(addr.String(), c)

	chain.Emit("TitleSet", "player", addr.String(), "title", title)
}

// isCardBack reports whether style names a design this realm can draw.
func isCardBack(style string) bool {
	for _, s := range cardBackStyles {
		if s == style {
			return true
		}
	}
	return false
}

// validTitle reports whether title is short and free of anything that could
// confuse a renderer.
func validTitle(title string) bool {
	if len(title) == 0 || len(title) > 16 {
		return false
	}
	for _, r := range title {
		switch {
		case r >= 'a' && r <= 'z',
			r >= 'A' && r <= 'Z',
			r >= '0' && r <= '9',
			r == ' ', r == '-', r == '_':
		default:
			return false
		}
	}
	return true
}
