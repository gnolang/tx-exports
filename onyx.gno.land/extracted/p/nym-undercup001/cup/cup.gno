// Package cup hides dice on a public chain.
//
// Everything a realm stores is public, so a realm cannot keep a player's dice
// secret. cup keeps them secret anyway, without a dealer, an oracle or any
// later trust, using one hash chain per player.
//
// When a player sits down they pick a random seed off-chain and publish only
// the tip of a sha256 chain built from it:
//
//	link[n] = seed
//	link[i] = sha256(link[i+1])
//	tip     = link[0]
//
// Links are revealed one at a time, walking back from the tip. A revealed link
// is checked with Follows (sha256(link[i]) == link[i-1]). Knowing link[i] says
// nothing about link[i+1], so a player's future links stay hidden.
//
// A hand for draw k is rolled from the player's link[k+1] and a salt that folds
// in every player's link[k]:
//
//	salt[k] = Salt(label, link[k] of every player, in seat order)
//	hand[k] = Roll(link[k+1], salt[k], dice)
//
// Why nobody can steer or peek:
//
//   - The whole chain is fixed by the tip, so a player cannot pick link[k+1]
//     after seeing the salt.
//   - The salt depends on the other players' link[k], which were hidden when the
//     tip was published, so nobody can grind a seed for good dice.
//   - Once salt[k] is public, each player can roll their own hand off-chain,
//     but nobody else can, because link[k+1] is still hidden.
//   - When the hand has to be shown, the player reveals link[k+1], anyone
//     re-rolls it, and that same reveal is what salt[k+1] is made of.
//
// The only choice a player keeps is to not reveal at all, which a game should
// treat as forfeiting.
package cup

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
)

// Size is the length in bytes of every link and salt.
const Size = sha256.Size

// MaxDice is the largest hand Roll will produce.
const MaxDice = 64

var (
	ErrBadHex    = errors.New("cup: link must be 64 hex characters")
	ErrBadLength = errors.New("cup: link must be 32 bytes")
)

// Hash returns sha256(b).
func Hash(b []byte) []byte {
	sum := sha256.Sum256(b)
	return sum[:]
}

// Follows reports whether link is the next link of a chain whose last
// revealed link is prev, that is whether sha256(link) == prev.
func Follows(link, prev []byte) bool {
	if len(link) != Size || len(prev) != Size {
		return false
	}
	return equal(Hash(link), prev)
}

// Chain builds a chain of n+1 links from seed. Chain(seed, n)[0] is the tip
// to publish and Chain(seed, n)[i] is the i-th link to reveal. Games call
// this off-chain; it is here so clients and tests share one definition.
func Chain(seed []byte, n int) [][]byte {
	if n < 0 {
		panic("cup: negative chain length")
	}
	links := make([][]byte, n+1)
	links[n] = Hash(seed) // never publish the raw seed itself
	for i := n - 1; i >= 0; i-- {
		links[i] = Hash(links[i+1])
	}
	return links
}

// Salt folds a label and a list of links into one 32-byte salt. Each link is
// written with its length, so different splits of the same bytes give
// different salts. The label should name the game and the draw, for example
// "gno.land/r/x/game:7:3", so that two draws never share a salt.
func Salt(label string, links [][]byte) []byte {
	buf := []byte("cup/salt/v1|")
	buf = append(buf, strconv.Itoa(len(label))...)
	buf = append(buf, ':')
	buf = append(buf, label...)
	for _, l := range links {
		buf = append(buf, '|')
		buf = append(buf, strconv.Itoa(len(l))...)
		buf = append(buf, ':')
		buf = append(buf, l...)
	}
	return Hash(buf)
}

// Roll returns n dice, each from 1 to 6, drawn from link and salt. The bytes
// come from sha256(link || salt || counter); a byte is used only if it is
// below 252, so every face is exactly as likely as the others.
func Roll(link, salt []byte, n int) []int {
	if n < 0 || n > MaxDice {
		panic("cup: dice count out of range")
	}
	dice := make([]int, 0, n)
	for counter := 0; len(dice) < n; counter++ {
		block := make([]byte, 0, len(link)+len(salt)+4)
		block = append(block, link...)
		block = append(block, salt...)
		block = append(block, byte(counter>>24), byte(counter>>16), byte(counter>>8), byte(counter))
		for _, b := range Hash(block) {
			if b >= 252 {
				continue
			}
			dice = append(dice, int(b%6)+1)
			if len(dice) == n {
				break
			}
		}
	}
	return dice
}

// Decode parses a link written as 64 hex characters.
func Decode(s string) ([]byte, error) {
	if len(s) != 2*Size {
		return nil, ErrBadHex
	}
	b, err := hex.DecodeString(s)
	if err != nil {
		return nil, ErrBadHex
	}
	if len(b) != Size {
		return nil, ErrBadLength
	}
	return b, nil
}

// Encode writes a link or salt as lowercase hex.
func Encode(b []byte) string {
	return hex.EncodeToString(b)
}

func equal(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	var diff byte
	for i := range a {
		diff |= a[i] ^ b[i]
	}
	return diff == 0
}
