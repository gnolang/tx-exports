package players

import (
	"chain"
	"strconv"
)

func assertServer(cur realm) {
	if server == "" || cur.Previous().Address() != server {
		panic("players: only the server can do this")
	}
}

func setMark(addr address, mark Mark) {
	assertValid(addr)
	if _, owned := playerIDOf(addr); owned {
		panic("players: only a fresh address can be marked")
	}
	setAddressEntry(addr, 0, mark)
	chain.Emit(
		"MarkSet",
		"address", addr.String(),
		"mark", strconv.Itoa(int(mark)),
	)
}

// MarkGuest marks a fresh address as a guest key, when the faucet funds it.
// An address that already belongs to a player cannot be marked, so a leaked
// server key cannot unrank existing wallets.
func MarkGuest(cur realm, addr address) {
	assertServer(cur)
	setMark(addr, Guest)
}

// MarkBot marks a fresh address as a bot key.
func MarkBot(cur realm, addr address) {
	assertServer(cur)
	setMark(addr, Bot)
}

// BindAddress attaches addr to a player after an email sign-in, and marks the
// player verified. With playerID 0 it creates a new player and returns its id.
// Email addresses themselves never reach the chain. The address must be a
// guest key (MarkGuest first), and the player must hold no wallet: a leaked
// server key can then neither take a wallet's player nor make a wallet.
func BindAddress(cur realm, playerID uint64, addr address) uint64 {
	assertServer(cur)
	if markOf(addr) != Guest {
		panic("players: the server binds only guest keys")
	}
	var player playerRecord
	if playerID == 0 {
		player = createPlayer(addr)
	} else {
		player = mustPlayer(playerID)
		assertNoWallet(player)
		bindAddress(&player, addr)
	}
	player.verified = true
	save(player)
	return player.id
}

// UnbindAddress detaches addr from a player, when a device signs out. The
// player must hold no wallet: its wallet manages its keys (RevokeKey).
func UnbindAddress(cur realm, playerID uint64, addr address) {
	assertServer(cur)
	player := mustPlayer(playerID)
	assertNoWallet(player)
	unbindAddress(&player, addr)
	save(player)
}

func assertNoWallet(player playerRecord) {
	if hasWallet(player) {
		panic("players: the server cannot change a wallet's player")
	}
}
