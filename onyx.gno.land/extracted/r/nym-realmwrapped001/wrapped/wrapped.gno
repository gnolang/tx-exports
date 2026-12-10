// Package wrapped is the Realm Wrapped season yearbook.
//
// Each season's recaps (a persona and achievements per address, built off chain from mainnet
// activity) are folded into one Merkle root, which the admin posts with SetRoot. An address signs
// the yearbook by proving its own leaf with Sign; the realm builds the leaf from the caller's
// address, so no one can sign with another address's recap. Other realms read the result with
// PersonaOf and HasAchievement.
//
// The leaf is "season|address|persona|ids", achievement ids sorted and comma-joined, in Tendermint's
// simple Merkle tree (crypto/merkle). batch/claim.go builds the same tree.
package wrapped

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/merkle"
	"encoding/hex"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
)

const maxMessage = 140 // runes

// The demo season takes any address, with no proof, so that someone with no mainnet season (a
// judge, a visitor) can try signing. Its signers are all "visitor".
const (
	demoSeason  = "demo"
	demoPersona = "visitor"
)

type season struct {
	root     []byte
	dataAsOf string // date of the data the root was built from
	final    bool   // the season is over; the root can no longer change
	open     bool   // the demo season: no root, SignDemo only
}

type entry struct {
	persona      string
	achievements []string
	message      string
	height       int64 // block of the latest signature
	hidden       bool  // message hidden by the admin; the signature still counts
}

var (
	admin     address
	self      string          // this realm's path on gnoweb, e.g. /r/g1…/wrapped
	seasons   = avl.NewTree() // season id → *season
	entries   = avl.NewTree() // "season/address" → *entry
	byPersona = avl.NewTree() // "season/persona/address" → nil
)

func init() {
	admin = unsafe.PreviousRealm().Address() // the deployer
	self = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
	seasons.Set(demoSeason, &season{open: true})
}

// SetRoot posts or replaces a season's root (hex). A final season can't change.
func SetRoot(cur realm, id, rootHex, dataAsOf string, final bool) {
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
	if s := getSeason(id); s != nil && s.final {
		panic("season " + id + " is final")
	}
	seasons.Set(id, &season{root: root, dataAsOf: dataAsOf, final: final})
}

// Sign records the caller's persona and achievements for a season, with a message of up to 140
// characters. proof is the leaf's sibling hashes as one hex string, index and total its place in
// the tree. Signing again replaces the message and takes the persona from the current root.
func Sign(cur realm, seasonID, persona, achievements string, index, total int, proof, message string) {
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
	leaf := seasonID + "|" + caller.String() + "|" + persona + "|" + achievements
	if !merkle.VerifySimpleProof(s.root, []byte(leaf), index, total, aunts) {
		panic("proof does not match the season root for this address")
	}
	var ids []string
	if achievements != "" {
		ids = strings.Split(achievements, ",")
	}
	record(seasonID, caller, persona, ids, message)
}

// SignDemo signs the demo season as a visitor: any address, no proof.
func SignDemo(cur realm, message string) {
	checkMessage(message)
	record(demoSeason, cur.Previous().Address(), demoPersona, nil, message)
}

func checkMessage(message string) {
	if utf8.RuneCountInString(message) > maxMessage {
		panic("message is longer than 140 characters")
	}
}

func record(seasonID string, addr address, persona string, ids []string, message string) {
	key := seasonID + "/" + addr.String()
	if old := getEntry(key); old != nil {
		byPersona.Remove(seasonID + "/" + old.persona + "/" + addr.String())
	}
	entries.Set(key, &entry{persona: persona, achievements: ids, message: message, height: runtime.ChainHeight()})
	byPersona.Set(seasonID+"/"+persona+"/"+addr.String(), nil)
}

// Hide hides a signer's message. The signature, persona and achievements stay.
func Hide(cur realm, seasonID string, addr address) {
	assertAdmin(cur)
	e := getEntry(seasonID + "/" + addr.String())
	if e == nil {
		panic("no signature to hide")
	}
	e.hidden = true
}

// SetAdmin hands the admin role to another address.
func SetAdmin(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic("invalid address")
	}
	admin = addr
}

// PersonaOf returns the persona an address signed with, or "" if it hasn't signed.
func PersonaOf(seasonID string, addr address) string {
	if e := getEntry(seasonID + "/" + addr.String()); e != nil {
		return e.persona
	}
	return ""
}

// HasAchievement reports whether an address signed a season with the achievement.
func HasAchievement(seasonID string, addr address, id string) bool {
	e := getEntry(seasonID + "/" + addr.String())
	if e == nil {
		return false
	}
	for _, a := range e.achievements {
		if a == id {
			return true
		}
	}
	return false
}

// Signers counts a season's signers with a persona.
func Signers(seasonID, persona string) int {
	n := 0
	prefix := seasonID + "/" + persona + "/"
	byPersona.Iterate(prefix, prefixEnd(prefix), func(string, any) bool {
		n++
		return false
	})
	return n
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

func getEntry(key string) *entry {
	v := entries.Get(key)
	if v == nil {
		return nil
	}
	return v.(*entry)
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

// prefixEnd: the first key after every key that starts with prefix (prefix ends in '/').
func prefixEnd(prefix string) string {
	return prefix[:len(prefix)-1] + "0" // '0' follows '/'
}
