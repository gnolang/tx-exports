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
	"gno.land/r/g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4/hq/archive"
	"gno.land/r/g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4/hq/aria"
	"gno.land/r/g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4/hq/badges"
	"gno.land/r/g1mf806xf5u6r2adwa3zkzs2tum6dgat89y7k9x4/hq/records"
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
	Archive   bool // judged on chain by Accuse, with no seal and no operator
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
	c := newCase(cur.PkgPath(), prev.Address(), level)
	chain.Emit("CaseRequested", "case", c.ID, "player", c.Player.String(), "level", strconv.Itoa(level))
	return c.ID
}

// OpenArchive opens Case 00 from the archive, with no game server. In this
// same transaction the archive writes the records and ARIA frames someone,
// so the trail names your own address as the signer. Accuse judges it.
func OpenArchive(cur realm, level int) string {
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
	c := newCase(cur.PkgPath(), prev.Address(), level)
	c.Archive = true
	c.Title = archive.Title()
	archive.Stage(cross(cur), c.ID, level)
	c.Status = StatusOpen
	c.Opened = runtime.ChainHeight()
	chain.Emit("ArchiveCaseOpened", "case", c.ID, "player", c.Player.String(), "level", strconv.Itoa(level))
	return c.ID
}

func newCase(self string, player address, level int) *Case {
	if badges.Clearance(player) < level {
		panic("casefile: your clearance is " + badges.LevelName(badges.Clearance(player)) +
			"; this case needs " + badges.LevelName(level))
	}
	if nsRelCache == "" { // remember our namespace for links in Render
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
	return c
}

// Seed seals the answer and titles the case. Operator only.
func Seed(cur realm, id, title, seal string) {
	mustOperator(cur)
	c := mustCase(id)
	if c.Archive || c.Status != StatusRequested {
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
	if c.Archive {
		// The rule for archive cases, in full: name the leaker, and cite the
		// trail entry of ARIA's frame-up. Nobody is asked; the chain decides.
		if judge(c, archive.Culprit(), archive.KeySeq(id)) {
			badges.Award(cross(cur), c.Player, c.ID)
			aria.Expose(cross(cur), c.Player, c.ID)
		}
	}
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
	if judge(c, culprit, keySeq) {
		badges.Award(cross(cur), c.Player, c.ID)
		aria.Expose(cross(cur), c.Player, c.ID)
	}
	return c.Status
}

// judge closes an accused case against the true answer. It reports whether
// the detective solved it; the caller then awards the badge.
func judge(c *Case, culprit string, keySeq int) bool {
	c.Culprit = culprit
	c.KeySeq = keySeq
	c.Closed = runtime.ChainHeight()
	ok := strings.EqualFold(c.Accused, culprit) && c.Evidence == keySeq
	if ok {
		c.Status = StatusSolved
		solved++
	} else {
		c.Status = StatusFailed
		failed++
	}
	chain.Emit("CaseClosed", "case", c.ID, "status", c.Status, "culprit", culprit)
	return ok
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
		`,"closed":` + strconv.FormatInt(c.Closed, 10) +
		`,"archive":` + strconv.FormatBool(c.Archive) + `}`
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
