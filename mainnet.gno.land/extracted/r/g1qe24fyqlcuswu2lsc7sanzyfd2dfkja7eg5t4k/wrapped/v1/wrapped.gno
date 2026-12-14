// Package wrapped is the Realm Wrapped season yearbook.
//
// Each season's recaps (a persona and achievements per address, built off chain from mainnet
// activity) are folded into one Merkle root, which the admin posts with SetRoot. An address signs
// the yearbook by proving its own leaf with Sign; the realm builds the leaf from the caller's
// address, so no one can sign with another address's recap. Other realms read the result with
// PersonaOf and HasAchievement.
//
// The leaf is "season|address|persona|ids|stats", achievement ids sorted and comma-joined and stats
// the card's numbers ("transactions,active days,mainnet day it arrived,top percent within its
// persona"), in Tendermint's simple Merkle tree (crypto/merkle). batch/claim.go builds the same tree.
//
// v3 draws each signature as its season card, the one on realmwrapped.wookjin.cloud, with the numbers
// the leaf now proves, and lists signers newest first. CardOf hands a card to other realms.
//
// The root is the admin's word, so it can be checked: every post is an event and names the mainnet
// block its data runs to, and `wrapped root <block>` (batch/) rebuilds the same root from mainnet.
package wrapped

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/merkle"
	"encoding/hex"
	"strconv"
	"strings"
	"unicode/utf8"

	"gno.land/p/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/card/v0"
	"gno.land/p/nt/avl/v0"
)

const maxMessage = 140 // runes

// The demo season takes any address, with no proof, so that someone with no mainnet season can
// try signing. Its signers are all "visitor".
const (
	demoSeason  = "demo"
	demoPersona = "visitor"
)

type season struct {
	root     []byte
	dataAsOf string         // date of the data the root was built from
	block    int            // the mainnet block that data runs to
	shares   map[string]int // persona or achievement → its share of the season's addresses, in basis points
	final    bool           // the season is over; the root can no longer change
	open     bool           // the demo season: no root, SignDemo only

	signers *avl.Tree      // address → *entry
	newest  address        // the last to sign first; the others follow by entry.prev
	count   map[string]int // persona → signers
	muted   *avl.Tree      // address → nil: those whose messages the admin hides
}

// entry is a signature. The signer pays a storage deposit for every object it adds, so an entry is a
// single one, with no slice or struct inside, and names its neighbours in the album instead of being
// listed in a tree of its own.
type entry struct {
	addr         address
	prev, next   address // who signed before it and after it; "" at the ends
	persona      string
	achievements string // ids, comma-joined
	asOf         string // the season's dataAsOf when it signed
	message      string
	height       int64 // block of the latest signature

	// the numbers on the card, proven with the leaf
	txs, days, arrived int
	top                int // percent within the persona; 0 without a rank
}

var (
	admin   address
	self    string          // this realm's path on gnoweb, e.g. /r/g1…/wrapped/v3
	seasons = avl.NewTree() // season id → *season
)

func init(cur realm) {
	admin = cur.Previous().Address() // the deployer
	self = strings.TrimPrefix(cur.PkgPath(), "gno.land")
	demo := newSeason()
	demo.open = true
	seasons.Set(demoSeason, demo)
}

func newSeason() *season {
	return &season{signers: avl.NewTree(), count: map[string]int{}, muted: avl.NewTree(), shares: map[string]int{}}
}

// SetRoot posts or replaces a season's root (hex), built from mainnet up to a block, with the share of its addresses that have each
// persona and achievement ("century=192,realm-hopper=445", in basis points), which sets the cards'
// rarities. A final season can't change. Signatures made under an earlier root stay.
func SetRoot(cur realm, id, rootHex, dataAsOf string, block int, shares string, final bool) {
	assertNoCoins()
	assertAdmin(cur)
	if !validID(id) {
		panic("season id must be lowercase letters, digits and dashes")
	}
	if id == demoSeason {
		panic("the demo season takes no root")
	}
	root, err := hex.DecodeString(rootHex)
	if err != nil || len(root) != 32 {
		panic("root must be 32 bytes of hex")
	}
	if len(dataAsOf) > 32 {
		panic("dataAsOf is longer than 32 bytes")
	}
	if block < 1 {
		panic("block must be the mainnet block the data runs to")
	}
	byID := parseShares(shares)
	s := getSeason(id)
	if s == nil {
		s = newSeason()
		seasons.Set(id, s)
	}
	if s.final {
		panic("season " + id + " is final")
	}
	s.root, s.dataAsOf, s.block, s.shares, s.final = root, dataAsOf, block, byID, final
	chain.Emit("RootPosted", "season", id, "root", rootHex, "block", strconv.Itoa(block), "final", strconv.FormatBool(final))
}

// Sign records the caller's persona, achievements and card for a season, with a message of up to 140
// characters. proof is the leaf's sibling hashes as one hex string, index and total its place in
// the tree. Signing again replaces the message and takes the rest from the current root.
func Sign(cur realm, seasonID, persona, achievements, numbers string, index, total int, proof, message string) {
	assertNoCoins()
	assertPerson(cur)
	caller := cur.Previous().Address()
	s := getSeason(seasonID)
	if s == nil {
		panic("unknown season " + seasonID)
	}
	if s.open {
		panic("the demo season is signed with SignDemo")
	}
	checkMessage(message)
	aunts, err := hex.DecodeString(proof)
	if err != nil {
		panic("proof must be hex")
	}
	leaf := strings.Join([]string{seasonID, caller.String(), persona, achievements, numbers}, "|")
	if !merkle.VerifySimpleProof(s.root, []byte(leaf), index, total, aunts) {
		panic("proof does not match the season root for this address")
	}
	e := &entry{persona: persona, achievements: achievements, asOf: s.dataAsOf, message: message}
	e.txs, e.days, e.arrived, e.top = parseStats(numbers)
	s.record(seasonID, caller, e)
}

// SignDemo signs the demo season as a visitor: any address, no proof.
func SignDemo(cur realm, message string) {
	assertNoCoins()
	assertPerson(cur)
	checkMessage(message)
	getSeason(demoSeason).record(demoSeason, cur.Previous().Address(), &entry{persona: demoPersona, message: message})
}

func checkMessage(message string) {
	if utf8.RuneCountInString(message) > maxMessage {
		panic("message is longer than 140 characters")
	}
}

// record adds an address's signature, or updates its earlier one, which keeps its place in the album.
func (s *season) record(id string, addr address, e *entry) {
	e.addr, e.height = addr, runtime.ChainHeight()
	if old := s.entry(addr); old != nil {
		s.count[old.persona]--
		e.prev, e.next = old.prev, old.next
		*old = *e
	} else {
		e.prev = s.newest
		if last := s.entry(s.newest); last != nil {
			last.next = addr
		}
		s.newest = addr
		s.signers.Set(addr.String(), e)
	}
	s.count[e.persona]++
	chain.Emit("Signed", "season", id, "address", addr.String(), "persona", e.persona)
}

// Unsign takes the caller's signature back. The chain returns its storage deposit to the caller.
func Unsign(cur realm, seasonID string) {
	assertNoCoins()
	assertPerson(cur)
	addr := cur.Previous().Address()
	e := getEntry(seasonID, addr)
	if e == nil {
		panic("no signature to take back")
	}
	s := getSeason(seasonID)
	if prev := s.entry(e.prev); prev != nil {
		prev.next = e.next
	}
	if next := s.entry(e.next); next != nil {
		next.prev = e.prev
	} else {
		s.newest = e.prev
	}
	s.signers.Remove(addr.String())
	s.count[e.persona]--
	chain.Emit("Unsigned", "season", seasonID, "address", addr.String())
}

func (s *season) entry(addr address) *entry {
	v := s.signers.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*entry)
}

// ids are the signature's achievements.
func (e *entry) ids() []string {
	if e.achievements == "" {
		return nil
	}
	return strings.Split(e.achievements, ",")
}

// parseStats reads a leaf's numbers. The root vouches for them, so anything else is a bad root.
func parseStats(numbers string) (txs, days, arrived, top int) {
	var n [4]int
	parts := strings.Split(numbers, ",")
	if len(parts) != len(n) {
		panic("the card needs four numbers")
	}
	for i, p := range parts {
		v, err := strconv.Atoi(p)
		if err != nil || v < 0 {
			panic("the card's numbers must be whole numbers")
		}
		n[i] = v
	}
	return n[0], n[1], n[2], n[3]
}

const maxShares = 64 // personas and achievements in a season

func parseShares(shares string) map[string]int {
	out := map[string]int{}
	if shares == "" {
		return out
	}
	parts := strings.Split(shares, ",")
	if len(parts) > maxShares {
		panic("too many shares")
	}
	for _, p := range parts {
		id, v, _ := strings.Cut(p, "=")
		n, err := strconv.Atoi(v)
		if err != nil || n < 0 || n > 10000 || !validID(id) {
			panic("shares must be id=basis points")
		}
		out[id] = n
	}
	return out
}

// Hide hides an address's messages in a season, or shows them again. It outlasts the signature, so
// signing again doesn't bring a hidden message back. The persona and the card stay.
func Hide(cur realm, seasonID string, addr address, hidden bool) {
	assertNoCoins()
	assertAdmin(cur)
	s := getSeason(seasonID)
	if s == nil {
		panic("unknown season " + seasonID)
	}
	if hidden {
		s.muted.Set(addr.String(), nil)
	} else {
		s.muted.Remove(addr.String())
	}
}

// SetAdmin hands the admin role to another address.
func SetAdmin(cur realm, addr address) {
	assertNoCoins()
	assertAdmin(cur)
	if !addr.IsValid() {
		panic("invalid address")
	}
	admin = addr
}

// Admin returns the address that can post roots and hide messages.
func Admin() address {
	return admin
}

// Root is a season's root (hex) and the mainnet block its data runs to; "" and 0 without one.
func Root(seasonID string) (rootHex string, block int) {
	if s := getSeason(seasonID); s != nil {
		return hex.EncodeToString(s.root), s.block
	}
	return "", 0
}

// PersonaOf returns the persona an address signed with, or "" if it hasn't signed.
func PersonaOf(seasonID string, addr address) string {
	if e := getEntry(seasonID, addr); e != nil {
		return e.persona
	}
	return ""
}

// HasAchievement reports whether an address signed a season with the achievement.
func HasAchievement(seasonID string, addr address, id string) bool {
	e := getEntry(seasonID, addr)
	if e == nil {
		return false
	}
	for _, a := range e.ids() {
		if a == id {
			return true
		}
	}
	return false
}

// CardOf is an address's card for a season, as a markdown image width pixels wide, or "" if it hasn't
// signed. For other realms' pages.
func CardOf(seasonID string, addr address, width int) string {
	if e := getEntry(seasonID, addr); e != nil {
		return getSeason(seasonID).card(seasonID, e).Markdown(width)
	}
	return ""
}

// card is what a signature's card shows.
func (s *season) card(id string, e *entry) card.Card {
	c := card.Card{
		Season: id, Persona: e.persona, Share: s.share(e.persona), Top: e.top,
		Txs: e.txs, Days: e.days, Arrived: e.arrived, Block: e.height, AsOf: e.asOf,
	}
	c.Rarity = card.RarityOf(c.Share)
	for _, a := range e.ids() {
		c.Earned = append(c.Earned, card.Earned{a, card.RarityOf(s.share(a))})
	}
	return c
}

// share is how many of the season's addresses have a persona or an achievement, in basis points; -1
// when the root came without it.
func (s *season) share(id string) int {
	if n, ok := s.shares[id]; ok {
		return n
	}
	return -1
}

// Signers counts a season's signers with a persona, or all of them when persona is "".
func Signers(seasonID, persona string) int {
	s := getSeason(seasonID)
	switch {
	case s == nil:
		return 0
	case persona == "":
		return s.signers.Size()
	}
	return s.count[persona]
}

// assertNoCoins: nothing here takes coins, so a call that sends some is refused rather than
// leaving them stuck in the realm.
func assertNoCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic("this realm takes no coins")
	}
}

// assertPerson: a signature is a person's, sent from a wallet, not a contract's.
func assertPerson(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("sign from a wallet, not from another realm")
	}
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
}

func getSeason(id string) *season {
	v := seasons.Get(id)
	if v == nil {
		return nil
	}
	return v.(*season)
}

func getEntry(seasonID string, addr address) *entry {
	s := getSeason(seasonID)
	if s == nil {
		return nil
	}
	return s.entry(addr)
}

func validID(id string) bool {
	if id == "" || len(id) > 32 {
		return false
	}
	for _, c := range id {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return true
}
