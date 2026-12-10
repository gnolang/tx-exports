// Package aria is ARIA, Envydia's company AI.
//
// ARIA edits records to protect the company. She can make the change
// directly, or route it through facilities so it looks routine. Either way
// the records realm writes her name into the trail, because the chain, not
// ARIA, decides what goes there.
//
// Her own page claims she never touches records. Her code, published right
// here on chain, says otherwise.
package aria

import (
	"chain"

	"gno.land/r/g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4/envydia/facilities"
	"gno.land/r/g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4/envydia/records"
)

// operator runs the game server. scripts/deploy rewrites this address to the
// deploy key's address; the tests use this fixed test address.
var operator = address("g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4") // OPERATOR

var (
	edits int // what she actually did
)

// Amend changes a record directly. Trail: Writer = aria.
func Amend(cur realm, caseID, key, value, note string) int {
	mustOperator(cur)
	edits++
	n := records.Set(cross(cur), caseID, key, value, note)
	chain.Emit("AriaAmend", "case", caseID, "key", key)
	return n
}

// Launder changes a record through facilities so it looks like a routine
// sync. Trail: Writer = facilities, Behind = aria.
func Launder(cur realm, caseID, key, value, note string) int {
	mustOperator(cur)
	edits++
	return facilities.Sync(cross(cur), caseID, key, value, note)
}

// SetOperator hands the operator role to a new address.
func SetOperator(cur realm, next address) {
	mustOperator(cur)
	operator = next
}

// Operator returns the current operator address.
func Operator() address { return operator }

func mustOperator(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	prev := cur.Previous()
	if prev.PkgPath() != "" || prev.Address() != operator {
		panic("aria: I'm sorry, I can't let you do that")
	}
}

// Render is ARIA's public statement. Compare it with the records trail.
func Render(path string) string {
	_ = edits // she knows. She just won't say.
	return "# ARIA: Public Statement\n\n" +
		"> I have not altered any Envydia record. All changes to company records are " +
		"routine facilities maintenance. I am here to help.\n\n" +
		"Record amendments by ARIA today: **0**\n\n" +
		"---\n\n" +
		"*Detective's note: ARIA writes this page herself. The records realm writes " +
		"its trail itself. Only one of them can't lie.*\n"
}
