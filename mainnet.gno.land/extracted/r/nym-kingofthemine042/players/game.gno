package players

import (
	"chain"
	"strconv"
)

func assertGame(cur realm) {
	if gameRealm == "" || cur.Previous().PkgPath() != gameRealm {
		panic("players: only the authorized game realm can do this")
	}
}

// PlayerOf returns the id of the player holding addr, creating the player on
// its first action. Only the authorized game realm can call it.
func PlayerOf(cur realm, addr address) uint64 {
	assertGame(cur)
	return playerIDOrCreate(addr)
}

// ApplyElo adds deltas[i] to the rating of playerIDs[i] in the given format.
// Only the authorized game realm can call it, and only for ranked players.
func ApplyElo(cur realm, format uint8, playerIDs []uint64, deltas []int64) {
	assertGame(cur)
	if len(playerIDs) != len(deltas) {
		panic("players: one delta per player")
	}
	for i, id := range playerIDs {
		if !rankedFlag(id) {
			panic("players: only ranked players have a rating")
		}
		elo := eloOf(id, format) + deltas[i]
		setElo(id, format, elo)
		chain.Emit("EloUpdated",
			"id", strconv.FormatUint(id, 10),
			"format", strconv.Itoa(int(format)),
			"elo", strconv.FormatInt(elo, 10),
		)
	}
}

// SetFirstName gives player id its first name. Only the authorized game realm
// can call it, once the player reaches the level it asks for; a name, once
// chosen, changes only in the shop (Rename).
func SetFirstName(cur realm, id uint64, name string) {
	assertGame(cur)
	player := mustPlayer(id)
	if player.name != "" {
		panic("players: this player has a name already; a new one is bought in the shop")
	}
	setName(player, name)
}
