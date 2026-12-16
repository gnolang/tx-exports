package shop

import (
	"chain"
	"strconv"

	"gno.land/r/nym-kingofthemine042/players"
)

// New names: a player's first name is free, on their card, once they reach
// the level the game realm asks for (NameLevel). After that, a new name costs
// diamonds: the shop takes them, then renames the player in r/players.

// DefaultRenameDiamonds is the price of a new name until the admin sets it:
// what the smallest pack gives.
const DefaultRenameDiamonds int64 = 400

// renameDiamonds is the price of a new name; 0 when new names are not for sale.
var renameDiamonds = DefaultRenameDiamonds

// Rename gives the caller's player a new name, for renameDiamonds of their
// diamonds.
func Rename(cur realm, name string) {
	rename(cur, cur.Previous().Address(), name)
}

// RenameFor gives the player of addr a new name with addr's diamonds, when
// the player asked the game server. Only the game server's key can call it.
func RenameFor(cur realm, addr address, name string) {
	assertServer(cur)
	if !addr.IsValid() {
		panic("shop: invalid address")
	}
	rename(cur, addr, name)
}

// rename takes the price of a new name from addr's diamonds, then renames
// their player; when r/players refuses the name, the transaction is undone,
// diamonds included.
func rename(cur realm, addr address, name string) {
	if renameDiamonds == 0 {
		panic("shop: new names are not for sale")
	}
	id, ok := players.PlayerIDOf(addr)
	if !ok {
		panic("shop: sign in to change your name")
	}
	keys := ownersOf(addr)
	if have := balanceOf(keys); have < renameDiamonds {
		panic("shop: a new name costs " + strconv.FormatInt(renameDiamonds, 10) + " diamonds; you have " + strconv.FormatInt(have, 10))
	}
	debit(keys, renameDiamonds)
	players.Rename(cross(cur), id, name)
	chain.Emit(
		"Renamed",
		"id", strconv.FormatUint(id, 10),
		"diamonds", strconv.FormatInt(renameDiamonds, 10),
	)
}
