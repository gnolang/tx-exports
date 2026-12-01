// Package names gives every Relay Worlds wallet one random, unique name, such as "Amber Heron 4271".
// It is one realm for the whole platform, so a player has the same name in every world and on every board.
// Nobody chooses a name. A Lobby calls Ensure when a wallet first creates, accepts or takes a seat,
// and a wallet may call it for itself. A name never changes, and no two wallets share one.
package names

import (
	"crypto/sha256"
	"encoding/binary"
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/page/v1"
)

const (
	// packagePath is this realm. scripts/prepare-realms rewrites the publisher.
	packagePath = "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/names/v1"

	// maxRolls bounds the rerolls for one name. With a million names taken, one roll
	// collides less than 1% of the time, so 32 in a row does not happen in practice.
	maxRolls = 32
	// maxBatch is how many addresses NamesOf answers in one read: a board's page and then some.
	maxBatch = 100
)

var (
	byAddr  avl.Tree // address -> name
	byName  avl.Tree // lower-case name -> address
	counter int64    // names given so far; it also feeds each roll
)

// Ensure gives addr a name if it has none, and returns the name.
// Anyone may call it: the caller cannot choose the name, so naming another wallet only spends
// the caller's own storage.
func Ensure(cur realm, addr address) string {
	if !addr.IsValid() {
		panic("Name a valid wallet.")
	}
	if name, ok := byAddr.Get(addr.String()).(string); ok {
		return name
	}
	height := runtime.ChainHeight()
	for attempt := 0; attempt < maxRolls; attempt++ {
		name := roll(addr, height, counter, attempt)
		key := strings.ToLower(name)
		if byName.Has(key) {
			continue
		}
		byAddr.Set(addr.String(), name)
		byName.Set(key, addr.String())
		counter++
		return name
	}
	panic("No free name came up. Try again in the next block.")
}

// roll is one candidate name: an adjective, a noun and a number from 1000 to 9999, picked by a
// SHA-256 of the address, the block height, the names given so far and the attempt.
func roll(addr address, height, given int64, attempt int) string {
	seed := addr.String() + "|" + strconv.FormatInt(height, 10) + "|" + strconv.FormatInt(given, 10) + "|" + strconv.Itoa(attempt)
	sum := sha256.Sum256([]byte(seed))
	number := 1000 + int(binary.BigEndian.Uint32(sum[2:6])%9000)
	return adjectives[sum[0]%128] + " " + nouns[sum[1]%128] + " " + strconv.Itoa(number)
}

// NameOf is the wallet's name, or "" when it has none yet.
func NameOf(addr address) string {
	name, _ := byAddr.Get(addr.String()).(string)
	return name
}

// AddressOf is the wallet with that name, in any letter case, or "" when nobody has it.
func AddressOf(name string) address {
	addr, _ := byName.Get(strings.ToLower(strings.TrimSpace(name))).(string)
	return address(addr)
}

// NamesOf answers a comma-separated list of up to 100 addresses with a JSON object of the
// named ones, such as {"g1…":"Amber Heron 4271"}. Wallets without a name are left out.
func NamesOf(addrs string) string {
	out := "{"
	if strings.TrimSpace(addrs) == "" {
		return "{}"
	}
	parts := strings.Split(addrs, ",")
	if len(parts) > maxBatch {
		panic("Ask for at most 100 addresses at a time.")
	}
	first := true
	for _, part := range parts {
		addr := address(strings.TrimSpace(part))
		name := NameOf(addr)
		if name == "" || !addr.IsValid() {
			continue
		}
		if !first {
			out += ","
		}
		first = false
		// Addresses and names are letters, digits and spaces, so neither needs escaping.
		out += `"` + addr.String() + `":"` + name + `"`
	}
	return out + "}"
}

// Count is how many wallets have a name.
func Count() int64 { return counter }

// Render is the gnoweb page: how names work, and a lookup by address or name.
func Render(path string) string {
	if path != "" {
		return lookup(path)
	}
	return "# Player names\n\n" +
		"Every Relay Worlds wallet gets one random name, such as **Amber Heron 4271**, the first time it plays. " +
		"Nobody chooses it, it never changes, and no two wallets share one. It is the same in every world, " +
		"so each name on a board is one player.\n\n" +
		page.Facts("Names given", strconv.FormatInt(counter, 10)) +
		"Look a player up by adding their address or name to this page's path, such as " +
		page.Link(":Amber Heron 4271", page.At(packagePath, "Amber Heron 4271")) + ".\n"
}

func lookup(path string) string {
	trail := page.Trail("Player names", page.Web(packagePath), "Lookup")
	text := strings.TrimSpace(path)
	if addr := address(text); addr.IsValid() {
		name := NameOf(addr)
		if name == "" {
			return trail + "# " + page.Text(text) + "\n\n" + page.Alert(page.Note, "No name yet.", "This wallet gets one the first time it plays.")
		}
		return trail + "# " + page.Text(name) + "\n\n" + page.Facts("Wallet", page.Addr(addr))
	}
	addr := AddressOf(text)
	if addr == "" {
		return trail + "# " + page.Text(text) + "\n\n" + page.Alert(page.Note, "Nobody has this name.", "Names are given at random. Check the spelling and the number.")
	}
	return trail + "# " + page.Text(NameOf(addr)) + "\n\n" + page.Facts("Wallet", page.Addr(addr))
}
