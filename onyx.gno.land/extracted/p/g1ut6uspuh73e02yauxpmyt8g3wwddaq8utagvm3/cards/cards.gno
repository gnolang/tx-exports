// Package cards deals playing cards fairly from a random value, one at a time.
//
// It never shuffles. A shuffled deck is an order that exists before the players
// decide, so somebody could know it. Here each card is picked evenly from the
// cards still in the shoe at the moment it is needed. Drawing without replacement
// has exactly the same odds as a full fair shuffle.
//
// The package knows no game, no money and no source of randomness. It is only as
// unpredictable as the value it is given: the caller must fix every decision
// BEFORE that value can be known by anyone.
//
// # Checking a card
//
// Number i (0, 1, 2, ...) of a [Random] is the first 8 bytes, big endian, of
//
//	sha256(domain "|" i "|" hex(value))
//
// To pick below n, numbers at or above the largest multiple of n that fits in 64
// bits are thrown away, so that no card is likelier than another; the pick is the
// first remaining number mod n. A shoe is counted through in the order of card
// numbers: all copies of card 0, then of card 1, and so on.
package cards

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"strconv"
)

// Size is the number of different cards. Card c has rank c%13, from 0 for the ace
// to 12 for the king, and suit c/13: spades, hearts, diamonds, clubs.
const Size = 52

// MaxDecks bounds a shoe.
const MaxDecks = 16

// Rank returns the card's rank: 0 is the ace, 9 the ten, 12 the king.
func Rank(card int) int {
	assertCard(card)
	return card % 13
}

// Name returns the card in two characters, such as "As" or "Td".
func Name(card int) string {
	assertCard(card)
	return "A23456789TJQK"[card%13:card%13+1] + "shdc"[card/13:card/13+1]
}

// Random is a stream of numbers derived from one random value.
type Random struct {
	domain string
	value  string
	next   int64
}

// NewRandom starts a stream. domain must be different for every use of the same
// value, or two uses would draw the same cards.
func NewRandom(value [32]byte, domain string) *Random {
	return &Random{domain: domain, value: hex.EncodeToString(value[:])}
}

// Below returns an evenly distributed number from 0 to n-1.
func (r *Random) Below(n int) int {
	if n < 1 {
		panic("cards: n must be positive")
	}
	m := uint64(n)
	// 2^64 mod m numbers at the top would favour the low results.
	excess := (^uint64(0)%m + 1) % m
	for {
		sum := sha256.Sum256([]byte(r.domain + "|" + strconv.FormatInt(r.next, 10) + "|" + r.value))
		r.next++
		if x := binary.BigEndian.Uint64(sum[:8]); x <= ^uint64(0)-excess {
			return int(x % m)
		}
	}
}

// Shoe is a number of decks from which some cards have been dealt.
type Shoe struct {
	left  [Size]int
	total int
}

// NewShoe returns decks full decks without the cards in dealt.
func NewShoe(decks int, dealt []int) *Shoe {
	if decks < 1 || decks > MaxDecks {
		panic("cards: decks must be 1.." + strconv.Itoa(MaxDecks))
	}
	s := &Shoe{total: decks * Size}
	for i := range s.left {
		s.left[i] = decks
	}
	for _, c := range dealt {
		s.take(c)
	}
	return s
}

// Left returns how many cards remain.
func (s *Shoe) Left() int { return s.total }

// Draw removes and returns one card, each remaining one being equally likely.
func (s *Shoe) Draw(r *Random) int {
	if s.total == 0 {
		panic("cards: the shoe is empty")
	}
	k := r.Below(s.total)
	for c, n := range s.left {
		if k < n {
			s.take(c)
			return c
		}
		k -= n
	}
	panic("cards: unreachable")
}

func (s *Shoe) take(card int) {
	assertCard(card)
	if s.left[card] == 0 {
		panic("cards: more copies of a card than decks")
	}
	s.left[card]--
	s.total--
}

func assertCard(card int) {
	if card < 0 || card >= Size {
		panic("cards: a card is 0..51")
	}
}
