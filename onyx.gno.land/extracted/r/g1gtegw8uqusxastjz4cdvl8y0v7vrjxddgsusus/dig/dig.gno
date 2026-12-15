// Package dig is a daily onchain Minesweeper. Each UTC day the operator posts
// a fingerprint of a hidden secret (plus the same secret timelocked to drand,
// so anyone can open it at midnight). Players play against signed answers from
// the operator's server, then send their move log here. Once the secret is out,
// this realm rebuilds every board, replays every move log, ranks the clears and
// pays SHARD, race stakes and backing pools. Nobody has to trust the server for
// the result: a wrong board or a lying answer is caught here.
package dig

import (
	"chain"
	"chain/runtime/unsafe"
	"crypto/ed25519"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1gtegw8uqusxastjz4cdvl8y0v7vrjxddgsusus/minefield"
)

const (
	PortalSupply = 500
	dayLayout    = "2006-01-02"
)

// Day is one UTC day of play.
type Day struct {
	Date       string
	Commit     string // sha256(secret), hex
	Tlock      string // the secret, timelock-encrypted to drand round DrandRound
	DrandRound int64  // drand quicknet round that unlocks Tlock (just after the day ends)
	RandRound  int64  // drand quicknet round mixed into every board (just after the day starts)
	Random     string // that round's randomness, hex
	Secret     string // hex, empty until revealed
	Portal     int    // Challenge of the Day Portal
	Runs       []string
	Awarded    bool
	Fraud      []string // proofs of a false answer, if any were ever reported
	PostedAt   time.Time
	RevealedAt time.Time
	RevealedBy address
}

var (
	owner          address
	operator       address
	operatorPubKey string // ed25519, hex
	treasury       address

	days = avl.NewTree() // date -> *Day

	// nowFn is replaced in tests.
	nowFn = func() time.Time { return time.Now() }
)

func init(cur realm) {
	owner = unsafe.OriginCaller()
	operator = owner
	treasury = owner
	initTokens(cur)
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func now() time.Time { return nowFn().UTC() }

func today() string { return now().Format(dayLayout) }

func dayStart(date string) time.Time {
	t, err := time.Parse(dayLayout, date)
	if err != nil {
		panic("date must be YYYY-MM-DD")
	}
	return t.UTC()
}

func dayEnd(date string) time.Time { return dayStart(date).Add(24 * time.Hour) }

func mustHex32(s, what string) string {
	s = strings.ToLower(s)
	b, err := hex.DecodeString(s)
	if err != nil || len(b) != 32 {
		panic(what + " must be 32 bytes of hex")
	}
	return s
}

func getDay(date string) *Day {
	v := days.Get(date)
	if v == nil {
		return nil
	}
	return v.(*Day)
}

func mustDay(date string) *Day {
	d := getDay(date)
	if d == nil {
		panic("no game posted for " + date)
	}
	return d
}

func assertOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("only the owner can do this")
	}
}

func assertOperator(cur realm) {
	a := cur.Previous().Address()
	if a != operator && a != owner {
		panic("only the operator can do this")
	}
}

// traitsOf reads a Portal's four rule traits.
func traitsOf(portal int) minefield.Traits {
	if portal < 1 || portal > PortalSupply {
		panic("Portal must be from 1 to 500")
	}
	c := portalTraits[(portal-1)*4 : portal*4]
	return minefield.Traits{
		Tier:   int(c[0] - '0'),
		Core:   int(c[1] - '0'),
		Shield: c[2] == '1',
		Sigil:  c[3] == '1',
	}
}

// featuredPortal picks the Challenge of the Day Portal from public facts.
func featuredPortal(date, commit, random string) int {
	seed := minefield.Seed(0, date, commit, random, "cotd")
	return minefield.NewRng(seed).Next(PortalSupply) + 1
}

// boardFor rebuilds a board once the day secret is out.
func boardFor(d *Day, portal int, scope string) *minefield.Board {
	if d.Secret == "" {
		panic("the day secret is not out yet")
	}
	return minefield.Generate(minefield.Seed(portal, d.Date, d.Secret, d.Random, scope), traitsOf(portal))
}

func verifySig(pub, msg, sig []byte) bool {
	if len(pub) != 32 || len(sig) != 64 {
		return false
	}
	return ed25519.Verify(pub, msg, sig)
}

// ---------------------------------------------------------------------------
// Owner settings
// ---------------------------------------------------------------------------

// SetOperator sets the server account that posts days, and its ed25519 key
// that signs tap answers.
func SetOperator(cur realm, addr address, pubKeyHex string) {
	assertOwner(cur)
	if !addr.IsValid() {
		panic("bad address")
	}
	mustHex32(pubKeyHex, "public key")
	operator = addr
	operatorPubKey = strings.ToLower(pubKeyHex)
	chain.Emit("OperatorSet", "operator", addr.String(), "pubkey", operatorPubKey)
}

func SetTreasury(cur realm, addr address) {
	assertOwner(cur)
	if !addr.IsValid() {
		panic("bad address")
	}
	treasury = addr
}

func TransferOwnership(cur realm, addr address) {
	assertOwner(cur)
	if !addr.IsValid() {
		panic("bad address")
	}
	owner = addr
}

// ---------------------------------------------------------------------------
// The day: fingerprint, randomness, reveal
// ---------------------------------------------------------------------------

// PostDay seals a day before it starts: the secret's fingerprint, the secret
// timelocked to drand round unlockRound, and the drand round whose randomness
// will be mixed into every board (randRound, which must come out after now).
func PostDay(cur realm, date, commitHex, tlockCipher string, unlockRound, randRound int64) {
	assertOperator(cur)
	if !now().Before(dayStart(date)) {
		panic("a day must be posted before it starts")
	}
	if getDay(date) != nil {
		panic("this day is already posted")
	}
	if unlockRound <= 0 || randRound <= 0 || randRound >= unlockRound {
		panic("bad drand rounds")
	}
	if len(tlockCipher) > 4096 {
		panic("timelock text too long")
	}
	d := &Day{
		Date:       date,
		Commit:     mustHex32(commitHex, "fingerprint"),
		Tlock:      tlockCipher,
		DrandRound: unlockRound,
		RandRound:  randRound,
		PostedAt:   now(),
	}
	days.Set(date, d)
	chain.Emit("DayPosted", "date", date, "commit", d.Commit, "unlockRound", strconv.FormatInt(unlockRound, 10))
}

// PostRandom records the drand randomness for the day's randRound. Browsers
// check it against drand's signature; Gno cannot check BLS signatures yet.
// Play opens once it is set.
func PostRandom(cur realm, date, randomHex string) {
	assertOperator(cur)
	d := mustDay(date)
	if d.Random != "" {
		panic("randomness already set")
	}
	if now().Before(dayStart(date)) {
		panic("the day has not started")
	}
	d.Random = mustHex32(randomHex, "randomness")
	d.Portal = featuredPortal(date, d.Commit, d.Random)
	chain.Emit("DayOpened", "date", date, "random", d.Random, "portal", strconv.Itoa(d.Portal))
}

// Reveal publishes the day secret once the day is over. Anyone can call it:
// drand opens the timelock at midnight, so the operator cannot sit on it.
func Reveal(cur realm, date, secretHex string) {
	d := mustDay(date)
	if d.Secret != "" {
		panic("already revealed")
	}
	if now().Before(dayEnd(date)) {
		panic("the day is not over")
	}
	f, err := minefield.Fingerprint(strings.ToLower(secretHex))
	if err != nil {
		panic(err.Error())
	}
	if f != d.Commit {
		panic("that secret does not match the fingerprint")
	}
	if d.Random == "" {
		// The day never opened; keep boards rebuildable anyway.
		d.Random = strings.Repeat("0", 64)
	}
	d.Secret = strings.ToLower(secretHex)
	d.RevealedAt = now()
	d.RevealedBy = cur.Previous().Address()
	chain.Emit("DayRevealed", "date", date, "secret", d.Secret)
}

// AnswerMessage is the exact text the operator signs for one tap answer.
// value is -1 for a mine, else the number of mines around. first is the
// player's first click (mines move away from it before the game starts).
func AnswerMessage(date string, portal int, scope string, first, idx, value int) string {
	return "dig-answer|v1|" + date + "|" + strconv.Itoa(portal) + "|" + scope + "|" +
		strconv.Itoa(first) + "|" + strconv.Itoa(idx) + "|" + strconv.Itoa(value)
}

// ReportFalseAnswer lets anyone prove, after the reveal, that the server
// signed a wrong answer. The proof is kept on the day for everyone to see.
func ReportFalseAnswer(cur realm, date string, portal int, scope string, first, idx, value int, sigHex string) {
	d := mustDay(date)
	b := boardFor(d, portal, scope)
	if idx < 0 || idx >= b.Cols*b.Rows || first < 0 || first >= b.Cols*b.Rows {
		panic("cell out of range")
	}
	sig, err := hex.DecodeString(sigHex)
	if err != nil {
		panic("bad signature hex")
	}
	pub, _ := hex.DecodeString(operatorPubKey)
	msg := AnswerMessage(date, portal, scope, first, idx, value)
	if !verifySig(pub, []byte(msg), sig) {
		panic("signature is not from the operator")
	}
	truth := b.FirstClick(first).Answer(idx)
	if truth == value {
		panic("that answer was correct")
	}
	proof := msg + "|truth=" + strconv.Itoa(truth)
	d.Fraud = append(d.Fraud, proof)
	chain.Emit("FalseAnswer", "date", date, "proof", proof, "by", cur.Previous().Address().String())
}
