package players

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
)

// setName gives player its name, once ValidateName accepts it and no other
// player holds it, and releases its previous one. Names are unique. The game
// realm gives a player their first name (SetFirstName), the shop changes it
// (Rename).
func setName(player playerRecord, name string) {
	if reason := ValidateName(name); reason != "" {
		panic(reason)
	}
	if owner, taken := nameOwner(name); taken && owner != player.id {
		panic("players: this name is taken")
	}
	clearName(&player)
	player.name = name
	nameOwners.Set(name, strconv.FormatUint(player.id, 10))
	save(player)
	chain.Emit(
		"NameChanged",
		"id", strconv.FormatUint(player.id, 10),
		"name", name,
	)
}

// AuthorizeKey lets a wallet delegate play to a game key generated on a
// device, so that game actions need no wallet confirmation. The key joins
// the wallet's player only when it calls AcceptKey with that player's id.
// Coins sent with the call are forwarded to the key to pay its gas.
func AuthorizeKey(cur realm, key address) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("players: AuthorizeKey must be called directly by a wallet")
	}
	if markOf(prev.Address()) != Unmarked {
		panic("players: only a wallet can authorize a game key")
	}
	assertValid(key)
	if _, owned := playerIDOf(key); owned {
		panic("players: this key already belongs to a player")
	}
	player := loadOrCreatePlayer(prev.Address())
	pendingKeys.Set(pendingKey(key, player.id), "")
	chain.Emit(
		"KeyAuthorized",
		"id", strconv.FormatUint(player.id, 10),
		"key", key.String(),
	)

	// IsUserCall above, then OriginSend: the pair docs/resources/effective-gno.md
	// asks for. In Gno v1.8.0 OriginSend lives only in chain/runtime/unsafe,
	// which tlin's rule, aimed at unsafe.PreviousRealm, flags as a whole.
	//nolint:unsafe-previous-realm
	coins := unsafe.OriginSend()
	if len(coins) > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), key, coins)
	}
}

// AcceptKey is called by a game key to join the player that authorized it.
// Naming the player prevents another wallet from capturing the key by
// authorizing it first.
func AcceptKey(cur realm, playerID uint64) {
	key := cur.Previous().Address()
	pendingEntry := pendingKey(key, playerID)
	if !pendingKeys.Has(pendingEntry) {
		panic("players: no pending authorization for this key")
	}
	player := mustPlayer(playerID)
	pendingKeys.Remove(pendingEntry)
	bindAddress(&player, key)
	setAddressEntry(key, player.id, Key) // a game key, not a wallet: it cannot authorize or revoke
	save(player)
}

// RevokeKey detaches another address from the caller's player, for example a
// game key on a lost device. Only a wallet of the player can: a game key
// stolen with its device cannot detach the wallet and keep the player. A
// wallet cannot revoke itself.
func RevokeKey(cur realm, addr address) {
	caller := cur.Previous().Address()
	id, ok := playerIDOf(caller)
	if !ok {
		panic("players: the caller has no player")
	}
	if markOf(caller) != Unmarked {
		panic("players: only a wallet can revoke an address")
	}
	if addr == caller {
		panic("players: an address cannot revoke itself")
	}
	player := mustPlayer(id)
	unbindAddress(&player, addr)
	save(player)
}
