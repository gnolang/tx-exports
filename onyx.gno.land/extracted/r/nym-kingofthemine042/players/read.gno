package players

import "gno.land/p/nym-kingofthemine042/codec/v1"

// PlayerInfo is a read-only copy of a player.
type PlayerInfo struct {
	ID        uint64
	Name      string
	Addresses []address
	Verified  bool
	Ranked    bool
	CreatedAt int64
}

// Player returns a copy of player id.
func Player(id uint64) (PlayerInfo, bool) {
	player, ok := lookupPlayer(id)
	if !ok {
		return PlayerInfo{}, false
	}
	addresses := make([]address, len(player.addresses))
	copy(addresses, player.addresses)
	return PlayerInfo{
		ID:        player.id,
		Name:      player.name,
		Addresses: addresses,
		Verified:  player.verified,
		Ranked:    rankedFlag(id),
		CreatedAt: player.createdAt,
	}, true
}

// PlayerIDOf returns the id of the player holding addr.
func PlayerIDOf(addr address) (uint64, bool) {
	return playerIDOf(addr)
}

// Elo returns the rating of player id in a format.
func Elo(id uint64, format uint8) int64 {
	return eloOf(id, format)
}

// IsRanked reports whether player id can play ranked matches.
func IsRanked(id uint64) bool {
	return rankedFlag(id)
}

// MarkOf returns the mark of addr.
func MarkOf(addr address) Mark {
	return markOf(addr)
}

// IsPendingKey reports whether key waits for AcceptKey(playerID).
func IsPendingKey(key address, playerID uint64) bool {
	return pendingKeys.Has(pendingKey(key, playerID))
}

// NameOwner returns the id of the player using name.
func NameOwner(name string) (uint64, bool) {
	return nameOwner(name)
}

func nameOwner(name string) (uint64, bool) {
	encoded, ok := nameOwners.Get(name)
	if !ok {
		return 0, false
	}
	return codec.Atou(encoded), true
}

// PlayerCount is the number of players.
func PlayerCount() int { return records.Size() }

// Admin is the address that manages this realm.
func Admin() address { return admin }

// PendingAdmin is the address ProposeAdmin named, until it calls AcceptAdmin;
// empty when no handover is pending.
func PendingAdmin() address { return pendingAdmin }

// Server is the game server's key; empty when there is none.
func Server() address { return server }

// GameRealm is the package path of the authorized game realm; empty when
// none is authorized.
func GameRealm() string { return gameRealm }

// ShopRealm returns the package path of the authorized shop realm.
func ShopRealm() string { return shopRealm }
