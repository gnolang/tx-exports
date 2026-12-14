package players

func assertShop(cur realm) {
	if shopRealm == "" || cur.Previous().PkgPath() != shopRealm {
		panic("players: only the authorized shop realm can do this")
	}
}

// Rename changes the name of player id, who has one. Only the authorized shop
// realm can call it, once the player has paid for the change.
func Rename(cur realm, id uint64, name string) {
	assertShop(cur)
	player := mustPlayer(id)
	if player.name == "" {
		panic("players: this player has no name yet")
	}
	if player.name == name {
		panic("players: this is the player's name already")
	}
	setName(player, name)
}
