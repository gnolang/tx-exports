package game

import (
	"strconv"

	"gno.land/r/nym-kingofthemine042/players"
)

// Names: a player who signed in chooses their first name on their card once
// they reach NameLevel, the level that opens ranked matches. The name lives in
// r/players. After that, a new name is bought in the shop, for diamonds
// (Rename in shop/v1).

// NameLevel is the level a player reaches before choosing their first name.
// The game server gives it to the app (nameLevel in
// apps/server/src/game/unlocks.ts): change them together.
const NameLevel int64 = 5

// SetName gives the caller's player their first name, once they reach
// NameLevel.
func SetName(cur realm, name string) {
	setFirstName(cur, cur.Previous().Address(), name)
}

// SetNameFor gives the player of addr their first name, when they save their
// card in the app; the game server pays the transaction. Only the server key
// can call it.
func SetNameFor(cur realm, addr address, name string) {
	assertServer(cur, "game: only the game server saves a card")
	setFirstName(cur, addr, name)
}

func setFirstName(cur realm, addr address, name string) {
	id := signedInPlayer(addr, "game: sign in to choose a name")
	if levelOf(profileOf(id).xp) < NameLevel {
		panic("game: reach level " + strconv.FormatInt(NameLevel, 10) + " to choose your name")
	}
	players.SetFirstName(cross(cur), id, name)
}
