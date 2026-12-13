// RevealCheck is an open yes/no poll with replaceable commitments.
// Everything sent to a chain, including failed reveal attempts, may become public.
package revealcheck

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
)

type ballot struct {
	digest   string
	revision int
	opened   bool
}

type poll struct {
	title      string
	close, end int64
	votes      map[address]ballot
	yes, no    int
}

var polls = make(map[int]*poll)
var total int

func user(cur realm) address {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("direct wallet call required")
	}
	noPayment()
	return cur.Previous().Address()
}

func noPayment() {
	if len(unsafe.OriginSend()) != 0 {
		panic("do not attach funds")
	}
}

func validHex(s string, size int) bool {
	if len(s) != size {
		return false
	}
	for i := 0; i < len(s); i++ {
		b := s[i]
		if !(b >= '0' && b <= '9' || b >= 'a' && b <= 'f') {
			return false
		}
	}
	return true
}

// Create starts an open poll. Both durations are measured in seconds.
func Create(cur realm, title string, voting, opening int) int {
	user(cur)
	return create(title, voting, opening)
}
func create(title string, voting, opening int) int {
	if len(title) < 1 || len(title) > 72 || strings.TrimSpace(title) == "" {
		panic("invalid title length")
	}
	for _, c := range title {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == ' ' || c == '?' || c == '-') {
			panic("use letters, digits, spaces, ? or -")
		}
	}
	if voting < 60 || voting > 604800 || opening < 60 || opening > 604800 {
		panic("each window must be 60 to 604800 seconds")
	}
	closeAt := time.Now().Unix() + int64(voting)
	total++
	polls[total] = &poll{title: title, close: closeAt, end: closeAt + int64(opening), votes: make(map[address]ballot)}
	return total
}

func (p *poll) phase() string {
	now := time.Now().Unix()
	if now < p.close {
		return "voting"
	}
	if now < p.end {
		return "reveal"
	}
	return "closed"
}

// Commit inserts at expected=0, then uses compare-and-swap for replacements.
// A cancelled transaction cannot advance the revision.
func Commit(cur realm, id, expected int, commitment string) int {
	return commit(user(cur), id, expected, commitment)
}
func commit(who address, id, expected int, commitment string) int {
	p := polls[id]
	if p == nil || p.phase() != "voting" {
		panic("voting unavailable")
	}
	old := p.votes[who]
	if old.revision != expected {
		panic("stale revision")
	}
	if !validHex(commitment, 64) || old.digest == commitment {
		panic("invalid or unchanged commitment")
	}
	p.votes[who] = ballot{digest: commitment, revision: expected + 1}
	return expected + 1
}

func seal(network, path string, id int, who address, choice, salt string) string {
	data := "revealcheck/v1|" + network + "|" + path + "|" + strconv.Itoa(id) + "|" + who.String() + "|" + choice + "|" + salt
	h := sha256.Sum256([]byte(data))
	return hex.EncodeToString(h[:])
}

// Reveal deliberately publishes the choice and 32-byte salt after voting closes.
func Reveal(cur realm, id int, choice, salt string) {
	openVote(user(cur), cur.PkgPath(), id, choice, salt)
}
func openVote(who address, pkg string, id int, choice, salt string) {
	p := polls[id]
	if p == nil || p.phase() != "reveal" {
		panic("outside reveal window")
	}
	b := p.votes[who]
	if b.revision == 0 || b.opened {
		panic("missing or already opened")
	}
	if (choice != "yes" && choice != "no") || !validHex(salt, 64) {
		panic("invalid opening")
	}
	if b.digest != seal(runtime.ChainID(), pkg, id, who, choice, salt) {
		panic("wrong opening")
	}
	b.opened = true
	p.votes[who] = b
	if choice == "yes" {
		p.yes++
	} else {
		p.no++
	}
}

// Current returns only the commitment and its lifecycle. Never send a secret to a view.
func Current(id int, voter address) (string, int, bool, string) {
	p := polls[id]
	if p == nil {
		return "", 0, false, "missing"
	}
	b := p.votes[voter]
	return b.digest, b.revision, b.opened, p.phase()
}
