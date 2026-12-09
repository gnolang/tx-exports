// Package sealedcalls is a commit-reveal forecasting journal.
//
// Anyone can open a yes/no question. Forecasters seal a probability on-chain
// as a salted sha256 commitment before the question closes, so nobody can
// copy their call and they cannot quietly change it afterwards. After the
// close they reveal; once the question's author resolves it, every revealed
// forecast is scored with the Brier score. Forecasts that are sealed but
// never revealed are scored as the worst possible call when the question is
// finalized, so "only reveal the winners" does not pay.
package sealedcalls

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	// Domain separator baked into every commitment.
	commitPrefix = "sealedcalls:v1"

	MinCommitBlocks = int64(10)     // shortest commit window (~40s on onyx)
	MaxCommitBlocks = int64(500000) // ~3 weeks on onyx
	MinRevealBlocks = int64(10)
	MaxRevealBlocks = int64(500000)

	MaxQuestionLen = 200
	MaxSaltLen     = 64
	MinSaltLen     = 8

	// Brier scores are kept in basis points: (p - o)^2 with p in 0..100.
	CoinFlipBrier = int64(2500)  // always saying 50%
	WorstBrier    = int64(10000) // 100% on the wrong side
)

type Status int

const (
	StatusOpen     Status = iota // commits accepted
	StatusClosed                 // commit window over, waiting for resolution
	StatusResolved               // outcome known, reveals still accepted
	StatusFinal                  // reveal window over and finalized
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClosed:
		return "closed"
	case StatusResolved:
		return "resolved"
	case StatusFinal:
		return "final"
	}
	return "unknown"
}

type Forecast struct {
	Forecaster  address
	Commitment  string // hex sha256
	CommittedAt int64
	Revealed    bool
	Prob        int // percent YES, 0..100 (valid only when Revealed)
	RevealedAt  int64
	Scored      bool
	Brier       int64
}

type Question struct {
	ID          uint64
	Text        string
	Author      address
	CreatedAt   int64
	CommitUntil int64 // last height at which Commit is accepted
	RevealUntil int64 // last height at which Reveal is accepted
	Resolved    bool
	Outcome     bool
	ResolvedAt  int64
	Finalized   bool
	forecasts   *avl.Tree // address string -> *Forecast
	order       []address
}

type Stats struct {
	Addr      address
	Sealed    int
	Revealed  int
	Scored    int
	Ghosted   int // sealed, never revealed, question finalized
	BrierSum  int64
	EdgeSum   int64 // sum of (CoinFlipBrier - Brier); > 0 beats a coin flip
	Questions int  // questions authored
}

var (
	questions = newTree() // padded id -> *Question
	nextID    uint64 = 1
	stats     = newTree() // address -> *Stats
	activity  []string        // recent events, newest last
)

// ---------------------------------------------------------------------------
// Public crossing API

// Ask opens a new yes/no question. The caller becomes its resolver.
// commitBlocks is how long forecasts can be sealed; revealBlocks how long
// they can be revealed after that.
func Ask(cur realm, text string, commitBlocks, revealBlocks int64) uint64 {
	caller := cur.Previous().Address()
	text = strings.TrimSpace(text)
	if text == "" {
		panic("question text is empty")
	}
	if len(text) > MaxQuestionLen {
		panic("question text longer than " + strconv.Itoa(MaxQuestionLen) + " bytes")
	}
	if commitBlocks < MinCommitBlocks || commitBlocks > MaxCommitBlocks {
		panic("commitBlocks out of range")
	}
	if revealBlocks < MinRevealBlocks || revealBlocks > MaxRevealBlocks {
		panic("revealBlocks out of range")
	}
	h := runtime.ChainHeight()
	q := &Question{
		ID:          nextID,
		Text:        text,
		Author:      caller,
		CreatedAt:   h,
		CommitUntil: h + commitBlocks,
		RevealUntil: h + commitBlocks + revealBlocks,
		forecasts:   avl.NewTree(),
	}
	questions.Set(idKey(q.ID), q)
	nextID++
	getStats(caller).Questions++
	logEvent("asked #" + u64(q.ID))
	chain.Emit("Ask", "id", u64(q.ID), "author", caller.String())
	return q.ID
}

// Commit seals (or re-seals) the caller's forecast on question id.
// commitment = hex(sha256("sealedcalls:v1:<id>:<caller>:<prob>:<salt>")).
// Use the HashCall helper or the /hash page to compute it.
func Commit(cur realm, id uint64, commitment string) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	if q.status(runtime.ChainHeight()) != StatusOpen {
		panic("commit window closed")
	}
	if caller == q.Author {
		panic("the question author resolves it and cannot forecast on it")
	}
	commitment = strings.ToLower(strings.TrimSpace(commitment))
	if len(commitment) != 64 || !isHex(commitment) {
		panic("commitment must be 64 hex characters (sha256)")
	}
	key := caller.String()
	if v := q.forecasts.Get(key); v != nil {
		f := v.(*Forecast)
		f.Commitment = commitment
		f.CommittedAt = runtime.ChainHeight()
		logEvent("re-sealed a call on #" + u64(id))
		return
	}
	q.forecasts.Set(key, &Forecast{
		Forecaster:  caller,
		Commitment:  commitment,
		CommittedAt: runtime.ChainHeight(),
	})
	q.order = append(q.order, caller)
	getStats(caller).Sealed++
	logEvent("sealed a call on #" + u64(id))
	chain.Emit("Commit", "id", u64(id), "forecaster", key)
}

// Reveal opens the caller's sealed forecast. Only allowed after the commit
// window closes and until the reveal window ends.
func Reveal(cur realm, id uint64, prob int, salt string) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	h := runtime.ChainHeight()
	if h <= q.CommitUntil {
		panic("too early: reveals open after block " + i64(q.CommitUntil))
	}
	if h > q.RevealUntil || q.Finalized {
		panic("reveal window closed")
	}
	v := q.forecasts.Get(caller.String())
	if v == nil {
		panic("no sealed call from this address")
	}
	f := v.(*Forecast)
	if f.Revealed {
		panic("already revealed")
	}
	if HashCall(id, caller, prob, salt) != f.Commitment {
		panic("reveal does not match the sealed commitment")
	}
	f.Revealed = true
	f.Prob = prob
	f.RevealedAt = h
	getStats(caller).Revealed++
	if q.Resolved {
		score(q, f)
	}
	logEvent(short(caller) + " revealed " + strconv.Itoa(prob) + "% on #" + u64(id))
	chain.Emit("Reveal", "id", u64(id), "forecaster", caller.String(), "prob", strconv.Itoa(prob))
}

// Resolve records the outcome. Only the question's author, only after the
// commit window closed, and only once.
func Resolve(cur realm, id uint64, outcome bool) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	if caller != q.Author {
		panic("only the question author can resolve")
	}
	h := runtime.ChainHeight()
	if h <= q.CommitUntil {
		panic("cannot resolve while the commit window is open")
	}
	if q.Resolved {
		panic("already resolved")
	}
	q.Resolved = true
	q.Outcome = outcome
	q.ResolvedAt = h
	for _, a := range q.order {
		f := q.forecasts.Get(a.String()).(*Forecast)
		if f.Revealed {
			score(q, f)
		}
	}
	logEvent("#" + u64(id) + " resolved " + yesNo(outcome))
	chain.Emit("Resolve", "id", u64(id), "outcome", yesNo(outcome))
}

// Finalize can be called by anyone once the question is resolved and its
// reveal window is over. Every sealed-but-unrevealed call is scored as the
// worst possible forecast and counted as "ghosted".
func Finalize(cur realm, id uint64) {
	q := mustGet(id)
	if !q.Resolved {
		panic("question not resolved yet")
	}
	if runtime.ChainHeight() <= q.RevealUntil {
		panic("reveal window still open until block " + i64(q.RevealUntil))
	}
	if q.Finalized {
		panic("already finalized")
	}
	q.Finalized = true
	for _, a := range q.order {
		f := q.forecasts.Get(a.String()).(*Forecast)
		if !f.Revealed && !f.Scored {
			f.Scored = true
			f.Brier = WorstBrier
			s := getStats(a)
			s.Ghosted++
			s.Scored++
			s.BrierSum += WorstBrier
			s.EdgeSum += CoinFlipBrier - WorstBrier
		}
	}
	logEvent("#" + u64(id) + " finalized")
	chain.Emit("Finalize", "id", u64(id))
}

// ---------------------------------------------------------------------------
// Read-only helpers

// HashCall returns the commitment a forecaster must seal.
func HashCall(id uint64, forecaster address, prob int, salt string) string {
	if prob < 0 || prob > 100 {
		panic("prob must be between 0 and 100")
	}
	if len(salt) < MinSaltLen || len(salt) > MaxSaltLen {
		panic("salt must be 8 to 64 characters")
	}
	if strings.Contains(salt, ":") {
		panic("salt must not contain ':'")
	}
	pre := commitPrefix + ":" + u64(id) + ":" + forecaster.String() + ":" + strconv.Itoa(prob) + ":" + salt
	sum := sha256.Sum256([]byte(pre))
	return hex.EncodeToString(sum[:])
}

// Brier returns the Brier score in basis points for a forecast of prob%
// YES against the outcome. 0 is perfect, 2500 is a coin flip, 10000 worst.
func Brier(prob int, outcome bool) int64 {
	o := 0
	if outcome {
		o = 100
	}
	d := int64(prob - o)
	return d * d
}

// QuestionCount returns how many questions exist.
func QuestionCount() int { return questions.Size() }

// GetStats returns a copy of an address's scoreboard row.
func GetStats(addr address) Stats {
	v := stats.Get(addr.String())
	if v == nil {
		return Stats{Addr: addr}
	}
	return *(v.(*Stats))
}

// ---------------------------------------------------------------------------
// internals

func score(q *Question, f *Forecast) {
	if f.Scored {
		return
	}
	f.Scored = true
	f.Brier = Brier(f.Prob, q.Outcome)
	s := getStats(f.Forecaster)
	s.Scored++
	s.BrierSum += f.Brier
	s.EdgeSum += CoinFlipBrier - f.Brier
}

func (q *Question) status(h int64) Status {
	if q.Finalized {
		return StatusFinal
	}
	if q.Resolved {
		return StatusResolved
	}
	if h <= q.CommitUntil {
		return StatusOpen
	}
	return StatusClosed
}

func mustGet(id uint64) *Question {
	v := questions.Get(idKey(id))
	if v == nil {
		panic("question #" + u64(id) + " not found")
	}
	return v.(*Question)
}

func getStats(a address) *Stats {
	if v := stats.Get(a.String()); v != nil {
		return v.(*Stats)
	}
	s := &Stats{Addr: a}
	stats.Set(a.String(), s)
	return s
}

func logEvent(s string) {
	activity = append(activity, "block "+i64(runtime.ChainHeight())+" · "+s)
	if len(activity) > 15 {
		activity = activity[len(activity)-15:]
	}
}

func idKey(id uint64) string {
	s := u64(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func isHex(s string) bool {
	for _, c := range s {
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

func u64(v uint64) string { return strconv.FormatUint(v, 10) }
func i64(v int64) string  { return strconv.FormatInt(v, 10) }

func yesNo(b bool) string {
	if b {
		return "YES"
	}
	return "NO"
}

func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func newTree() *avl.Tree { return avl.NewTree() }
