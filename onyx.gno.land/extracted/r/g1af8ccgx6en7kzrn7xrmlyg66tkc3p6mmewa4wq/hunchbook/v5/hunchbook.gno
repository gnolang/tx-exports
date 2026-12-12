// Package hunchbook is a public scorebook for yes/no forecasts.
//
// Anyone can ask a yes/no question with a closing time. Anyone else can put
// a probability on it, and change it as often as they like until the
// question closes; only the last forecast counts. After the close, the
// person who asked resolves the question yes or no and names the source.
// Every forecast is then scored with the Brier score, a few at a time so no
// single transaction needs a lot of gas, and each forecaster's record builds
// up on chain: how many questions, the mean score, the skill against a coin
// flip, and a calibration table.
//
// No coins are involved. The only thing at stake is your record.
package hunchbook

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1af8ccgx6en7kzrn7xrmlyg66tkc3p6mmewa4wq/brier"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	minTitleLen    = 8
	maxTitleLen    = 140
	maxSourceLen   = 200
	minCloseMins   = 1
	maxCloseMins   = 60 * 24 * 365 // one year
	maxForecasters = 100           // most forecasters one question can take
	settleBatch    = 8             // most forecasts scored by one transaction
	minPct         = 1
	maxPct         = 99

	// A forecaster joins the leaderboard after this many scored forecasts,
	// on questions from at least this many different askers.
	boardMinN      = 3
	boardMinAskers = 2

	// The leaderboard is a list of at most this many forecasters.
	boardSize = 10

	// If the asker has not resolved a question this long after it closed,
	// anyone can void it, so it stops showing as pending.
	abandonSecs = int64(30 * 24 * 60 * 60)
)

// Question statuses.
const (
	StatusOpen     = "open"     // taking forecasts until it closes, then waiting for the asker
	StatusScoring  = "scoring"  // answered; forecasts are being scored, anyone can call Settle
	StatusResolved = "resolved" // answered yes or no, every forecast scored
	StatusVoided   = "voided"   // cancelled, nothing scored
)

// Entry is one forecaster's latest probability on one question.
type Entry struct {
	By      address
	Pct     int
	At      int64 // unix seconds of the latest change
	Changes int   // how many times it was set, including the first
	Score   int   // Brier score in basis points; -1 until scored
}

// Question is a yes/no question and the forecasts on it.
type Question struct {
	ID       int
	Title    string
	Asker    address // also the only one who can resolve it
	Created  int64
	Closes   int64
	Cap      int // most forecasters this question takes
	Status   string
	Yes      bool   // the answer, once answered
	Source   string // where the answer came from, or why it was voided
	Settled  int64  // unix seconds of the answer or void
	Scored   int    // how many forecasts are scored so far
	order    []address
	byAddr   *avl.Tree // address -> *Entry
	pctTotal int       // sum of current forecasts, for the crowd average
}

// Profile is everything the realm knows about one address.
type Profile struct {
	Addr   address
	Record brier.Record
	Asked  []int
	Joined []int     // questions this address forecast on
	Askers []address // the first distinct askers of questions scored so far, at most boardMinAskers
}

var (
	questions = avl.NewTree() // id key -> *Question
	profiles  = avl.NewTree() // address -> *Profile
	top       []string        // the leaderboard: at most boardSize sort keys, best first
	lastID    int
)

// Ask opens a new yes/no question that closes closeMins minutes from now.
// limit is the most forecasters it takes (1 to 100); 0 means 100. The
// caller becomes its asker and is the one who resolves it, so the asker
// cannot forecast on it.
func Ask(cur realm, title string, closeMins int, limit int) int {
	asker := cur.Previous().Address()
	title = oneLine(title)
	n := len([]rune(title))
	if n < minTitleLen || n > maxTitleLen {
		panic(ufmt.Sprintf("question must be %d to %d characters", minTitleLen, maxTitleLen))
	}
	if closeMins < minCloseMins || closeMins > maxCloseMins {
		panic(ufmt.Sprintf("closeMins must be between %d and %d", minCloseMins, maxCloseMins))
	}
	if limit == 0 {
		limit = maxForecasters
	}
	if limit < 1 || limit > maxForecasters {
		panic(ufmt.Sprintf("limit must be 0 (meaning %d) or between 1 and %d", maxForecasters, maxForecasters))
	}
	now := time.Now().Unix()
	lastID++
	q := &Question{
		ID:      lastID,
		Title:   title,
		Asker:   asker,
		Created: now,
		Closes:  now + int64(closeMins)*60,
		Cap:     limit,
		Status:  StatusOpen,
		byAddr:  avl.NewTree(),
	}
	questions.Set(key(q.ID), q)
	p := profile(asker)
	p.Asked = append(p.Asked, q.ID)
	chain.Emit("QuestionAsked", "id", strconv.Itoa(q.ID), "asker", asker.String(),
		"closes", strconv.FormatInt(q.Closes, 10), "limit", strconv.Itoa(limit))
	return q.ID
}

// Forecast sets the caller's probability, in whole percent from 1 to 99,
// that question id resolves yes. It can be changed until the question
// closes; only the latest value is scored.
func Forecast(cur realm, id int, pct int) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	if q.Status != StatusOpen {
		panic("question is " + q.Status)
	}
	now := time.Now().Unix()
	if now >= q.Closes {
		panic("question has closed")
	}
	if caller == q.Asker {
		panic("the asker resolves this question and cannot forecast on it")
	}
	if pct < minPct || pct > maxPct {
		panic(ufmt.Sprintf("forecast must be between %d and %d percent", minPct, maxPct))
	}
	if v := q.byAddr.Get(caller.String()); v != nil {
		f := v.(*Entry)
		q.pctTotal += pct - f.Pct
		f.Pct = pct
		f.At = now
		f.Changes++
	} else {
		if len(q.order) >= q.Cap {
			panic(ufmt.Sprintf("question already has %d forecasters", q.Cap))
		}
		q.byAddr.Set(caller.String(), &Entry{By: caller, Pct: pct, At: now, Changes: 1, Score: -1})
		q.order = append(q.order, caller)
		q.pctTotal += pct
		p := profile(caller)
		p.Joined = append(p.Joined, id)
	}
	chain.Emit("Forecast", "id", strconv.Itoa(id), "by", caller.String(), "pct", strconv.Itoa(pct))
}

// Resolve answers question id with "yes" or "no" and starts scoring. Only
// the asker can resolve, only after the question closes, and the source (a
// link or short note saying where the answer came from) is required.
//
// Resolve scores the first 3 forecasts itself. A question with more than 3
// forecasters then stays in the "scoring" state until anyone has called
// Settle enough times to score the rest.
func Resolve(cur realm, id int, answer string, source string) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	if caller != q.Asker {
		panic("only the asker can resolve this question")
	}
	if q.Status != StatusOpen {
		panic("question is already " + q.Status)
	}
	now := time.Now().Unix()
	if now < q.Closes {
		panic("question has not closed yet")
	}
	var yes bool
	switch strings.ToLower(strings.TrimSpace(answer)) {
	case "yes":
		yes = true
	case "no":
		yes = false
	default:
		panic("answer must be yes or no")
	}
	q.Source = cleanSource(source)
	q.Yes = yes
	q.Settled = now
	q.Status = StatusScoring
	chain.Emit("QuestionAnswered", "id", strconv.Itoa(id), "answer", yesNo(yes),
		"forecasters", strconv.Itoa(len(q.order)))
	score(q, settleBatch)
}

// Settle scores the next n forecasts (at most 3 per call) of a question
// that has been answered but not fully scored. Anyone can call it; it does
// not change the answer. Call it again until the question shows as resolved.
func Settle(cur realm, id int, n int) {
	q := mustGet(id)
	if q.Status != StatusScoring {
		panic("question is " + q.Status + ", nothing to score")
	}
	if n < 1 {
		panic("n must be at least 1")
	}
	if n > settleBatch {
		n = settleBatch
	}
	score(q, n)
}

// score scores up to n more forecasts of an answered question and, when
// the last one is done, marks the question resolved.
func score(q *Question, n int) {
	for n > 0 && q.Scored < len(q.order) {
		a := q.order[q.Scored]
		f := q.byAddr.Get(a.String()).(*Entry)
		p := profile(a)
		f.Score = p.Record.Add(f.Pct, q.Yes)
		p.noteAsker(q.Asker)
		updateBoard(p)
		q.Scored++
		n--
	}
	if q.Scored == len(q.order) {
		q.Status = StatusResolved
		chain.Emit("QuestionResolved", "id", strconv.Itoa(q.ID), "answer", yesNo(q.Yes),
			"forecasters", strconv.Itoa(len(q.order)))
	} else {
		chain.Emit("QuestionScoring", "id", strconv.Itoa(q.ID), "scored", strconv.Itoa(q.Scored),
			"of", strconv.Itoa(len(q.order)))
	}
}

// Void cancels question id without scoring anything. The asker can void an
// open question at any time (for example, if it turned out to be
// ambiguous). Anyone can void a question the asker left unresolved for 30
// days after it closed.
func Void(cur realm, id int, reason string) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	if q.Status != StatusOpen {
		panic("question is already " + q.Status)
	}
	now := time.Now().Unix()
	if caller != q.Asker && now < q.Closes+abandonSecs {
		panic("only the asker can void this question until 30 days after it closes")
	}
	reason = cleanSource(reason)
	if caller != q.Asker {
		reason = "Not resolved within 30 days of closing. " + reason
		reason = truncRunes(strings.TrimSpace(reason), maxSourceLen)
	}
	q.Status = StatusVoided
	q.Source = reason
	q.Settled = now
	chain.Emit("QuestionVoided", "id", strconv.Itoa(id), "by", caller.String())
}

// QuestionCount returns how many questions have been asked.
func QuestionCount() int { return lastID }

// QuestionInfo returns a question's status, its answer ("yes", "no" or ""
// until answered), the number of forecasters and the crowd average in
// percent (-1 if nobody forecast).
func QuestionInfo(id int) (string, string, int, int) {
	q := mustGet(id)
	ans := ""
	if q.Status == StatusScoring || q.Status == StatusResolved {
		ans = yesNo(q.Yes)
	}
	return q.Status, ans, len(q.order), q.crowd()
}

// ScoredCount returns how many forecasts on question id are scored so far.
func ScoredCount(id int) int { return mustGet(id).Scored }

// ForecastOf returns addr's current forecast on question id and its score
// in basis points (-1 until scored). pct is 0 if addr has not forecast.
func ForecastOf(id int, addr address) (int, int) {
	q := mustGet(id)
	v := q.byAddr.Get(addr.String())
	if v == nil {
		return 0, -1
	}
	f := v.(*Entry)
	return f.Pct, f.Score
}

// RecordOf returns how many of addr's forecasts have been scored, the mean
// Brier score in basis points (-1 if none) and the skill against a coin
// flip in percent.
func RecordOf(addr address) (int, int, int) {
	v := profiles.Get(addr.String())
	if v == nil {
		return 0, -1, 0
	}
	p := v.(*Profile)
	return p.Record.N, p.Record.Mean(), p.Record.Skill()
}

func (q *Question) crowd() int {
	if len(q.order) == 0 {
		return -1
	}
	n := len(q.order)
	return (q.pctTotal + n/2) / n
}

func profile(a address) *Profile {
	if v := profiles.Get(a.String()); v != nil {
		return v.(*Profile)
	}
	p := &Profile{Addr: a}
	profiles.Set(a.String(), p)
	return p
}

// noteAsker remembers asker, until boardMinAskers different ones are known.
func (p *Profile) noteAsker(asker address) {
	if len(p.Askers) >= boardMinAskers {
		return
	}
	for _, a := range p.Askers {
		if a == asker {
			return
		}
	}
	p.Askers = append(p.Askers, asker)
}

// updateBoard keeps the leaderboard after a new score. The board is one
// stored list of at most boardSize sort keys, best mean score first, then
// more scored forecasts, then the address. A score takes p out of the list
// if it is there and puts it back in its place if it qualifies and is good
// enough, so the work is a few steps over a list of ten and does not grow
// with the number of forecasters. Nothing else is read or written.
//
// Because only ten are kept, a listed forecaster whose mean gets worse stays
// listed (at a lower place) even if someone unlisted would now rank above
// them; that person appears the next time one of their forecasts is scored.
func updateBoard(p *Profile) {
	addr := p.Addr.String()
	rows := make([]string, 0, boardSize)
	for _, k := range top {
		if keyAddr(k) != addr {
			rows = append(rows, k)
		}
	}
	if p.Record.N >= boardMinN && len(p.Askers) >= boardMinAskers {
		mean := p.Record.Sum * 1000000 / p.Record.N // mean in millionths of a basis point
		k := pad(mean, 14) + "/" + pad(1000000-p.Record.N, 7) + "/" + addr
		at := len(rows)
		for i, r := range rows {
			if k < r {
				at = i
				break
			}
		}
		if at < boardSize {
			rows = append(rows, "")
			copy(rows[at+1:], rows[at:])
			rows[at] = k
		}
	}
	if len(rows) > boardSize {
		rows = rows[:boardSize]
	}
	top = rows
}

// keyAddr is the address at the end of a leaderboard sort key.
func keyAddr(k string) string { return k[strings.LastIndex(k, "/")+1:] }

func mustGet(id int) *Question {
	v := questions.Get(key(id))
	if v == nil {
		panic(ufmt.Sprintf("there is no question %d", id))
	}
	return v.(*Question)
}

// key pads ids so the tree iterates in numeric order.
func key(id int) string { return pad(id, 10) }

func pad(n, width int) string {
	if n < 0 {
		n = 0
	}
	s := strconv.Itoa(n)
	if len(s) >= width {
		return s
	}
	return strings.Repeat("0", width-len(s)) + s
}

func yesNo(b bool) string {
	if b {
		return "yes"
	}
	return "no"
}

func cleanSource(s string) string {
	s = oneLine(s)
	if s == "" {
		panic("give a source or reason")
	}
	return truncRunes(s, maxSourceLen)
}

// oneLine collapses all whitespace, including newlines, to single spaces.
func oneLine(s string) string {
	return strings.Join(strings.Fields(s), " ")
}

func truncRunes(s string, n int) string {
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return string(r[:n])
}
