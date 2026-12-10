// Package casefile is the Envydia case office: it opens cases, takes
// accusations, and judges them.
//
// The true answer to every case is sealed on chain before the player
// starts: the case office stores a hash of it. After the player accuses,
// anyone holding the answer can reveal it, and this realm checks it against
// the seal. Nobody, not the game server and not ARIA, can change the answer
// after seeing the accusation.
package casefile

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4/envydia/badges"
	"gno.land/r/g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4/envydia/records"
)

// Case statuses.
const (
	StatusRequested = "requested" // player asked for a case
	StatusOpen      = "open"      // answer sealed, evidence being written
	StatusAccused   = "accused"   // player has named a culprit
	StatusSolved    = "solved"
	StatusFailed    = "failed"
)

// Case is one investigation.
type Case struct {
	ID        string
	Player    address
	Level     int
	Status    string
	Title     string
	Seal      string // hex sha256(culprit|keySeq|salt)
	Accused   string
	Evidence  int // trail seq the player says proves it
	Culprit   string
	KeySeq    int
	Opened    int64
	Closed    int64
	Requested int64
}

// operator runs the game server. scripts/deploy rewrites this address to the
// deploy key's address; the tests use this fixed test address.
var operator = address("g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4") // OPERATOR

var (
	cases    avl.Tree // id -> *Case
	byPlayer avl.Tree // address string -> []string
	nextID   int
	solved   int
	failed   int
)

// Open is the player's first transaction: ask the case office for a case at
// a clearance level. Higher levels need badges.
func Open(cur realm, level int) string {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("casefile: cases are opened by detectives, not realms")
	}
	if level < badges.LevelVisitor || level > badges.LevelInspector {
		panic("casefile: no such clearance level")
	}
	player := prev.Address()
	if badges.Clearance(player) < level {
		panic("casefile: your clearance is " + badges.LevelName(badges.Clearance(player)) +
			"; this case needs " + badges.LevelName(level))
	}
	if nsRelCache == "" { // remember our namespace for links in Render
		self := cur.PkgPath()
		nsRelCache = strings.TrimPrefix(self[:strings.LastIndex(self, "/")+1], "gno.land/r/")
	}
	nextID++
	id := "c" + strconv.Itoa(nextID)
	c := &Case{
		ID:        id,
		Player:    player,
		Level:     level,
		Status:    StatusRequested,
		Requested: runtime.ChainHeight(),
	}
	cases.Set(id, c)
	var ids []string
	if v := byPlayer.Get(player.String()); v != nil {
		ids = v.([]string)
	}
	byPlayer.Set(player.String(), append(ids, id))
	chain.Emit("CaseRequested", "case", id, "player", player.String(), "level", strconv.Itoa(level))
	return id
}

// Seed seals the answer and titles the case. Operator only.
func Seed(cur realm, id, title, seal string) {
	mustOperator(cur)
	c := mustCase(id)
	if c.Status != StatusRequested {
		panic("casefile: case already seeded")
	}
	if len(seal) != 64 {
		panic("casefile: seal must be a hex sha256")
	}
	c.Title = title
	c.Seal = seal
	c.Status = StatusOpen
	c.Opened = runtime.ChainHeight()
	chain.Emit("CaseSealed", "case", id, "seal", seal)
}

// Accuse is the player's second transaction: name the culprit and point to
// the trail entry that proves it.
func Accuse(cur realm, id, suspect string, evidenceSeq int) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	c := mustCase(id)
	if cur.Previous().Address() != c.Player || !cur.Previous().IsUserCall() {
		panic("casefile: only the detective on this case can accuse")
	}
	if c.Status != StatusOpen {
		panic("casefile: case is " + c.Status)
	}
	e, ok := records.GetEntry(evidenceSeq)
	if !ok || e.Case != id {
		panic("casefile: that trail entry is not part of this case")
	}
	if suspect == "" || len(suspect) > 64 {
		panic("casefile: name a suspect (up to 64 characters)")
	}
	c.Accused = suspect
	c.Evidence = evidenceSeq
	c.Status = StatusAccused
	chain.Emit("Accused", "case", id, "suspect", suspect, "evidence", strconv.Itoa(evidenceSeq))
}

// Reveal opens the seal. Anyone may call it: the hash check is the authority.
func Reveal(cur realm, id, culprit string, keySeq int, salt string) string {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	c := mustCase(id)
	if c.Status != StatusAccused {
		panic("casefile: nothing to reveal; case is " + c.Status)
	}
	if SealOf(culprit, keySeq, salt) != c.Seal {
		panic("casefile: that answer does not match the seal")
	}
	c.Culprit = culprit
	c.KeySeq = keySeq
	c.Closed = runtime.ChainHeight()
	if strings.EqualFold(c.Accused, culprit) && c.Evidence == keySeq {
		c.Status = StatusSolved
		solved++
		badges.Award(cross(cur), c.Player, id)
	} else {
		c.Status = StatusFailed
		failed++
	}
	chain.Emit("CaseClosed", "case", id, "status", c.Status, "culprit", culprit)
	return c.Status
}

// SealOf computes the seal for an answer: hex sha256("culprit|keySeq|salt").
func SealOf(culprit string, keySeq int, salt string) string {
	sum := sha256.Sum256([]byte(strings.ToLower(culprit) + "|" + strconv.Itoa(keySeq) + "|" + salt))
	return hex.EncodeToString(sum[:])
}

// SetOperator hands the operator role to a new address.
func SetOperator(cur realm, next address) {
	mustOperator(cur)
	operator = next
}

// GetCase returns a copy of a case by id.
func GetCase(id string) (Case, bool) {
	v := cases.Get(id)
	if v == nil {
		return Case{}, false
	}
	return *(v.(*Case)), true
}

// CasesOf returns a player's case ids, oldest first.
func CasesOf(player address) []string {
	if v := byPlayer.Get(player.String()); v != nil {
		src := v.([]string)
		out := make([]string, len(src))
		copy(out, src)
		return out
	}
	return nil
}

// Stats returns totals: cases opened, solved, failed.
func Stats() (int, int, int) { return nextID, solved, failed }

// CaseJSON returns a case as JSON, for the game client.
func CaseJSON(id string) string {
	c, ok := GetCase(id)
	if !ok {
		return "null"
	}
	return `{"id":` + strconv.Quote(c.ID) +
		`,"player":` + strconv.Quote(c.Player.String()) +
		`,"level":` + strconv.Itoa(c.Level) +
		`,"status":` + strconv.Quote(c.Status) +
		`,"title":` + strconv.Quote(c.Title) +
		`,"seal":` + strconv.Quote(c.Seal) +
		`,"accused":` + strconv.Quote(c.Accused) +
		`,"evidence":` + strconv.Itoa(c.Evidence) +
		`,"culprit":` + strconv.Quote(c.Culprit) +
		`,"keySeq":` + strconv.Itoa(c.KeySeq) +
		`,"requested":` + strconv.FormatInt(c.Requested, 10) +
		`,"opened":` + strconv.FormatInt(c.Opened, 10) +
		`,"closed":` + strconv.FormatInt(c.Closed, 10) + `}`
}

// Operator returns the current operator address.
func Operator() address { return operator }

func mustCase(id string) *Case {
	v := cases.Get(id)
	if v == nil {
		panic("casefile: no case " + id)
	}
	return v.(*Case)
}

func mustOperator(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	prev := cur.Previous()
	if prev.PkgPath() != "" || prev.Address() != operator {
		panic("casefile: operator only")
	}
}
