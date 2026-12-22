// Package handshake keeps proof that two or more parties agreed on something.
//
// Everyone signs the same short statement off-chain, for free. Anyone then calls Seal once with all the
// signatures; the realm checks them and keeps the statement. Other realms ask Verified(id) or Get(id).
// The signers need no GNOT and no account: a party is just an ed25519 public key.
//
// A record proves that the holders of those keys agreed. It does not prove that the statement is true, and
// the app name is only a label: check that the keys are the ones you expect.
package handshake

import (
	"chain"
	"chain/runtime"
	"crypto/ed25519"
	"crypto/sha256"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	domain     = "handshake/v1"
	minParties = 2
	maxParties = 8
)

var (
	ErrText      = errors.New("handshake: app is 1-24 of a-z 0-9 -, topic 1-64 and body 1-280 printable ASCII without backticks")
	ErrKeys      = errors.New("handshake: need 2-8 different ed25519 keys, lowercase hex, sorted, comma separated")
	ErrSignature = errors.New("handshake: every party must sign this exact statement")
	ErrStale     = errors.New("handshake: an equal or later statement is already sealed")
	ErrSeq       = errors.New("handshake: seq cannot be negative")
	ErrLinked    = errors.New("handshake: this key already belongs to an address")
)

// this Gno has no encoding/hex: lowercase only, which is also all Seal accepts
const digits = "0123456789abcdef"

func hexOf(b []byte) string {
	out := make([]byte, len(b)*2)
	for i, c := range b {
		out[i*2], out[i*2+1] = digits[c>>4], digits[c&15]
	}
	return string(out)
}

func unhex(s string) ([]byte, error) {
	if len(s)%2 != 0 {
		return nil, ErrKeys
	}
	out := make([]byte, len(s)/2)
	for i := range out {
		hi, lo := strings.IndexByte(digits, s[i*2]), strings.IndexByte(digits, s[i*2+1])
		if hi < 0 || lo < 0 {
			return nil, ErrKeys
		}
		out[i] = byte(hi<<4 | lo)
	}
	return out, nil
}

// Record is one sealed agreement.
type Record struct {
	ID     string
	App    string // who uses it, e.g. "emerge"
	Topic  string // what it is about, e.g. one match
	Seq    int    // a later agreement about the same topic replaces an earlier one
	Body   string // what everyone agreed on
	Keys   string // the parties, comma separated
	Height int64
	By     address // who paid to seal it; says nothing about the parties
}

var (
	records avl.Tree // id -> *Record
	byApp   avl.Tree // app + "/" + padded number -> id, in the order first sealed
	counts  avl.Tree // app -> int
	owners  avl.Tree // key -> address
)

// Message is the exact text every party signs.
func Message(app, topic string, seq int, body, keys string) string {
	return strings.Join([]string{domain, app, topic, strconv.Itoa(seq), body, keys}, "\n")
}

// RecordID names the agreement between these keys about this topic. Nobody else can take it.
func RecordID(app, topic, keys string) string {
	sum := sha256.Sum256([]byte(strings.Join([]string{domain, app, topic, keys}, "\n")))
	return hexOf(sum[:16])
}

// Seal checks the signatures (hex, comma separated, in the order of keys), stores the statement and returns its id.
func Seal(cur realm, app, topic string, seq int, body, keys, sigs string) string {
	if !isApp(app) || !isText(topic, 64) || !isText(body, 280) {
		panic(ErrText)
	}
	if seq < 0 {
		panic(ErrSeq)
	}
	pubs := parseKeys(keys)
	signed := strings.Split(sigs, ",")
	if len(signed) != len(pubs) {
		panic(ErrSignature)
	}
	msg := []byte(Message(app, topic, seq, body, keys))
	for i, pub := range pubs {
		sig, err := unhex(signed[i])
		if err != nil || !ed25519.Verify(pub, msg, sig) {
			panic(ErrSignature)
		}
	}

	id := RecordID(app, topic, keys)
	old := records.Get(id)
	known := old != nil
	if known && old.(*Record).Seq >= seq {
		panic(ErrStale)
	}
	records.Set(id, &Record{id, app, topic, seq, body, keys, runtime.ChainHeight(), cur.Previous().Address()})
	if !known {
		n := Count(app)
		byApp.Set(app+"/"+pad(n), id)
		counts.Set(app, n+1)
	}
	chain.Emit("Sealed", "id", id, "app", app, "topic", topic, "seq", strconv.Itoa(seq))
	return id
}

// Verified reports whether this agreement was sealed.
func Verified(id string) bool { return records.Has(id) }

// Get returns a copy of a sealed agreement.
func Get(id string) (Record, bool) {
	v := records.Get(id)
	if v == nil {
		return Record{}, false
	}
	return *v.(*Record), true
}

// Count returns how many agreements an app has sealed.
func Count(app string) int {
	if v := counts.Get(app); v != nil {
		return v.(int)
	}
	return 0
}

// LinkMessage is the text a key signs to say "I belong to this address".
func LinkMessage(addr address) string { return domain + " link\n" + addr.String() }

// Link ties a signing key to the caller's address, once and for good. Optional: agreements work without it.
func Link(cur realm, key, sig string) {
	pub, err := unhex(key)
	if err != nil || len(pub) != 32 || key != strings.ToLower(key) {
		panic(ErrKeys)
	}
	if owners.Has(key) {
		panic(ErrLinked)
	}
	caller := cur.Previous().Address()
	raw, err := unhex(sig)
	if err != nil || !ed25519.Verify(pub, []byte(LinkMessage(caller)), raw) {
		panic(ErrSignature)
	}
	owners.Set(key, caller)
	chain.Emit("Linked", "key", key, "address", caller.String())
}

// OwnerOf returns the address a key was linked to, or an empty address.
func OwnerOf(key string) address {
	if v := owners.Get(key); v != nil {
		return v.(address)
	}
	return ""
}

func parseKeys(keys string) [][]byte {
	list := strings.Split(keys, ",")
	if len(list) < minParties || len(list) > maxParties {
		panic(ErrKeys)
	}
	out := make([][]byte, 0, len(list))
	for i, k := range list {
		pub, err := unhex(k)
		if err != nil || len(pub) != 32 || k != strings.ToLower(k) || (i > 0 && list[i-1] >= k) {
			panic(ErrKeys)
		}
		out = append(out, pub)
	}
	return out
}

func isApp(s string) bool {
	if len(s) < 1 || len(s) > 24 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '-' {
			return false
		}
	}
	return true
}

func isText(s string, max int) bool {
	if len(s) < 1 || len(s) > max {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < ' ' || s[i] > '~' || s[i] == '`' {
			return false
		}
	}
	return true
}

func pad(n int) string {
	s := strconv.Itoa(n)
	return strings.Repeat("0", 10-len(s)) + s
}
