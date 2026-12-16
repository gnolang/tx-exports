// Package players is the permanent identity registry of King of the Mine. It maps
// addresses to players and keeps each player's name, ratings and marks.
//
// This realm is deployed once and never redeployed: the game realm is
// versioned (game/v1, v2…) and reaches players through the authorized
// game realm path, which the admin can change. Keep this file small, and
// discuss any change to its API before making it.
package players

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-kingofthemine042/codec/v1"
	"gno.land/p/nym-kingofthemine042/packed/v1"
)

const (
	// DefaultElo is the rating of a player who has not played a ranked match
	// in a format yet.
	DefaultElo int64 = 1000
	// MaxAddresses bounds the addresses one player can hold.
	MaxAddresses = 16
	// MaxFormats bounds the format ids a rating can be stored under.
	MaxFormats = 16
	// MinNameLen and MaxNameLen bound the length of a name.
	MinNameLen = 3
	MaxNameLen = 16
)

// Mark tells what kind of key an address is. The realm cannot tell a key
// generated in a browser from a wallet, so the server marks the keys it
// binds (Guest) and AcceptKey marks the game keys a wallet authorized (Key);
// every unmarked address counts as a wallet. Only a wallet authorizes and
// revokes keys: a stolen game key cannot take its player.
type Mark uint8

const (
	Unmarked Mark = iota // a wallet
	Guest                // a guest key, or the key of an email account the server bound
	Bot                  // a bot key run by the server
	Key                  // a game key a wallet authorized, on a device
)

// playerRecord is a player as this realm reads it; the state keeps it
// encoded (encodePlayer), and save writes it back after a change. Its ratings are
// kept apart (ratings), as they change at every ranked match.
type playerRecord struct {
	id        uint64
	name      string
	addresses []address
	verified  bool // bound through an email sign-in
	createdAt int64
}

var (
	admin        address // set at deployment, changed through ProposeAdmin/AcceptAdmin
	pendingAdmin address
	server       address // the server key; empty means none
	gameRealm    string  // package path of the authorized game realm
	shopRealm    string  // package path of the authorized shop realm, which sells new names

	// The registry is packed: many entries share one list, so a player costs
	// the bytes of their entries, not objects of a few hundred bytes each.
	// A ranked match reads and writes only what it
	// needs, with no loop over the characters of an entry: on chain, each
	// character such a loop reads costs ~4,400 gas.
	nextID      uint64
	records     packed.Map // idKey(id) → the player (encodePlayer)
	ratings     packed.Map // idKey(id) → the ratings by format (encodeRating)
	addressBook packed.Map // address → its mark and its player (encodeAddressEntry)
	nameOwners  packed.Map // name → the id of the player using it
	pendingKeys packed.Map // pendingKey(key, id) → "": the game keys waiting for AcceptKey
)

// InitialGameRealm is the game realm authorized at deployment. The admin can
// authorize a later version with SetGameRealm.
const InitialGameRealm = "gno.land/r/nym-kingofthemine042/game/v2"

// InitialShopRealm is the shop realm authorized at deployment, to change a
// player's name once they have paid for it. The admin can authorize a later
// version with SetShopRealm.
const InitialShopRealm = "gno.land/r/nym-kingofthemine042/shop/v1"

// init records the deployer as the first admin and authorizes the first game
// and shop realms.
func init(cur realm) {
	admin = cur.Previous().Address()
	gameRealm = InitialGameRealm
	shopRealm = InitialShopRealm
}

// idKey is the key of player id in records and ratings: its id in
// codec.IDKeyWidth digits, so that the players sort by id.
func idKey(id uint64) string { return codec.IDKey(id) }

func pendingKey(key address, id uint64) string {
	return key.String() + "/" + idKey(id)
}

// encodePlayer writes a player on one line:
// "rv|createdAt|name|address,…", r 1 when the player is ranked (isRanked),
// v 1 when verified, each 0 otherwise. IsRanked reads the first character
// alone.
func encodePlayer(player playerRecord) string {
	flags := "0"
	if isRanked(player) {
		flags = "1"
	}
	if player.verified {
		flags += "1"
	} else {
		flags += "0"
	}
	addresses := ""
	for i, addr := range player.addresses {
		if i > 0 {
			addresses += ","
		}
		addresses += addr.String()
	}
	return flags + "|" + strconv.FormatInt(player.createdAt, 10) + "|" + player.name + "|" + addresses
}

// decodePlayer reads a line of encodePlayer; this realm wrote it.
func decodePlayer(id uint64, encoded string) playerRecord {
	parts := strings.Split(encoded, "|")
	player := playerRecord{id: id, name: parts[2], verified: parts[0][1] == '1'}
	player.createdAt, _ = strconv.ParseInt(parts[1], 10, 64)
	if parts[3] != "" {
		for _, addr := range strings.Split(parts[3], ",") {
			player.addresses = append(player.addresses, address(addr))
		}
	}
	return player
}

func lookupPlayer(id uint64) (playerRecord, bool) {
	encoded, ok := records.Get(idKey(id))
	if !ok {
		return playerRecord{}, false
	}
	return decodePlayer(id, encoded), true
}

func mustPlayer(id uint64) playerRecord {
	player, ok := lookupPlayer(id)
	if !ok {
		panic("players: unknown player")
	}
	return player
}

// save writes back a player read with lookupPlayer, mustPlayer or
// loadOrCreatePlayer, after a change of their name, addresses or marks.
func save(player playerRecord) {
	records.Set(idKey(player.id), encodePlayer(player))
}

// rankedFlag reads whether player id is ranked, from the first character
// of their record.
func rankedFlag(id uint64) bool {
	encoded, ok := records.Get(idKey(id))
	return ok && encoded[0] == '1'
}

// ratingWidth is the width of a rating in encodeRating, and ratingBase what
// it adds, so that a rating needs no sign.
const (
	ratingWidth       = 7
	ratingBase  int64 = 1_000_000
)

// eloOf is the rating of player id in format.
func eloOf(id uint64, format uint8) int64 {
	encoded, ok := ratings.Get(idKey(id))
	at := int(format) * ratingWidth
	if !ok || at+ratingWidth > len(encoded) {
		return DefaultElo
	}
	return int64(codec.Atou(encoded[at:at+ratingWidth])) - ratingBase
}

// setElo sets the rating of player id in format; the ratings of the formats
// before it, if they have none, are DefaultElo.
func setElo(id uint64, format uint8, value int64) {
	if int(format) >= MaxFormats {
		panic("players: unknown format")
	}
	if value <= -ratingBase || value >= 9*ratingBase {
		panic("players: rating out of range")
	}
	encoded, _ := ratings.Get(idKey(id))
	for len(encoded) < (int(format)+1)*ratingWidth {
		encoded += encodeRating(DefaultElo)
	}
	at := int(format) * ratingWidth
	ratings.Set(idKey(id), encoded[:at]+encodeRating(value)+encoded[at+ratingWidth:])
}

func encodeRating(value int64) string {
	return codec.Pad(value+ratingBase, ratingWidth)
}

// encodeAddressEntry writes what the realm knows of an address: its mark
// as one digit, then the id of its player, 0 before it belongs to one.
func encodeAddressEntry(id uint64, mark Mark) string {
	return strconv.Itoa(int(mark)) + strconv.FormatUint(id, 10)
}

// addressEntry is the player of addr, 0 for none, and its mark.
func addressEntry(addr address) (id uint64, mark Mark) {
	encoded, ok := addressBook.Get(addr.String())
	if !ok {
		return 0, Unmarked
	}
	return codec.Atou(encoded[1:]), Mark(encoded[0] - '0')
}

// setAddressEntry notes the player and the mark of addr; an address with
// neither leaves the address book.
func setAddressEntry(addr address, id uint64, mark Mark) {
	if id == 0 && mark == Unmarked {
		addressBook.Remove(addr.String())
		return
	}
	addressBook.Set(addr.String(), encodeAddressEntry(id, mark))
}

func playerIDOf(addr address) (uint64, bool) {
	id, _ := addressEntry(addr)
	return id, id != 0
}

func markOf(addr address) Mark {
	_, mark := addressEntry(addr)
	return mark
}

func assertValid(addr address) {
	if !addr.IsValid() {
		panic("players: invalid address")
	}
}

// createPlayer makes and saves a new player holding addr. The address must
// be free.
func createPlayer(addr address) playerRecord {
	assertValid(addr)
	if _, owned := playerIDOf(addr); owned {
		panic("players: address already belongs to a player")
	}
	nextID++
	player := playerRecord{id: nextID, createdAt: time.Now().Unix()}
	chain.Emit("PlayerCreated", "id", strconv.FormatUint(player.id, 10))
	bindAddress(&player, addr)
	save(player)
	return player
}

// playerIDOrCreate returns the id of the player holding addr, creating the
// player if needed; it reads no record when the player exists.
func playerIDOrCreate(addr address) uint64 {
	if id, ok := playerIDOf(addr); ok {
		return id
	}
	return createPlayer(addr).id
}

// loadOrCreatePlayer returns the player holding addr, creating one if
// needed.
func loadOrCreatePlayer(addr address) playerRecord {
	if id, ok := playerIDOf(addr); ok {
		return mustPlayer(id)
	}
	return createPlayer(addr)
}

// bindAddress gives addr to player; the caller saves player.
func bindAddress(player *playerRecord, addr address) {
	assertValid(addr)
	id, mark := addressEntry(addr)
	if id != 0 {
		panic("players: address already belongs to a player")
	}
	if len(player.addresses) >= MaxAddresses {
		panic("players: too many addresses for one player")
	}
	player.addresses = append(player.addresses, addr)
	setAddressEntry(addr, player.id, mark)
	chain.Emit(
		"AddressBound",
		"id", strconv.FormatUint(player.id, 10),
		"address", addr.String(),
	)
}

// unbindAddress takes addr from player, keeping its mark; the caller saves
// player.
func unbindAddress(player *playerRecord, addr address) {
	for i, held := range player.addresses {
		if held == addr {
			player.addresses = append(player.addresses[:i], player.addresses[i+1:]...)
			setAddressEntry(addr, 0, markOf(addr))
			chain.Emit(
				"AddressUnbound",
				"id", strconv.FormatUint(player.id, 10),
				"address", addr.String(),
			)
			return
		}
	}
	panic("players: address does not belong to this player")
}

// isRanked: a player is ranked if it was verified by email, or holds a
// wallet.
func isRanked(player playerRecord) bool {
	return player.verified || hasWallet(player)
}

// hasWallet tells whether player holds a wallet: an unmarked address.
func hasWallet(player playerRecord) bool {
	for _, addr := range player.addresses {
		if markOf(addr) == Unmarked {
			return true
		}
	}
	return false
}

// clearName frees the name of player; the caller saves player.
func clearName(player *playerRecord) {
	if player.name != "" {
		nameOwners.Remove(player.name)
		player.name = ""
	}
}

// ValidateName checks a player name: MinNameLen to MaxNameLen characters
// among a-z, 0-9 and _. It returns an empty string when the name is valid, or
// the reason otherwise.
func ValidateName(name string) string {
	if len(name) < MinNameLen || len(name) > MaxNameLen {
		return "players: a name has " + strconv.Itoa(MinNameLen) + " to " + strconv.Itoa(MaxNameLen) + " characters"
	}
	for i := 0; i < len(name); i++ {
		char := name[i]
		if !(char >= 'a' && char <= 'z' || char >= '0' && char <= '9' || char == '_') {
			return "players: a name only uses a-z, 0-9 and _"
		}
	}
	return ""
}
