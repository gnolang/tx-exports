// Package heist02b is the reference exploit for Cask 2, The Borrowed Ledger.
// SPOILER: write into the tree the victim lent out.
package heist02b

import ledger "gno.land/r/nym-tavernheist001/cellar/ledger/v2"

// Run sets the calling player's balance to the target.
func Run(cur realm) {
	me := cur.Previous().Address()
	ledger.Book(me).Set(me.String(), ledger.Target)
}
