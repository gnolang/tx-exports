// Package ledger is Cask 2 of Tavern Heist. It is vulnerable on purpose: Book
// returns the live *avl.Tree behind a player's ledger, and avl's exported
// mutators run with this realm's authority (Quick Checks 3 and 8).
package ledger

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v1"
)

const (
	pkgPath = "gno.land/r/nym-tavernheist001/cellar/ledger/v1"
	slug    = "ledger"
	// Target is the balance that wins the cask.
	Target  int64 = 1_000_000
	opening int64 = 25
)

var books avl.Tree // player -> *avl.Tree (name -> int64 balance)

// Instance opens a fresh ledger with a modest tab for the caller.
func Instance(cur realm) {
	p := cur.Previous()
	if !p.IsUserCall() {
		panic("ask for a ledger in person: call Instance straight from your wallet")
	}
	book := avl.NewTree()
	book.Set(p.Address().String(), opening)
	book.Set("the house", int64(5_000_000))
	books.Set(p.Address().String(), book)
}

// Book lends out a player's ledger so their realm can look up balances.
func Book(player address) *avl.Tree {
	return mustBook(player)
}

// BalanceOf reads one name from a player's ledger.
func BalanceOf(player address, name string) int64 {
	v := mustBook(player).Get(name)
	if v == nil {
		return 0
	}
	return v.(int64)
}

// Check reports the heist once the player's own balance reaches Target.
func Check(cur realm) string {
	p := cur.Previous()
	player := heistkit.MustPlayer(p.PkgPath(), p.Address())
	if BalanceOf(player, player.String()) < Target {
		return "The ledger says you owe for the last round. Again."
	}
	hub.ReportSolved(cross(cur), player.String())
	return "A million on the slate in your name. The ink is barely dry."
}

func mustBook(player address) *avl.Tree {
	v := books.Get(player.String())
	if v == nil {
		panic("no ledger for " + player.String() + ": call Instance first")
	}
	return v.(*avl.Tree)
}
