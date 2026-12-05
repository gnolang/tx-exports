// Package hall is Seerhall: a forecasting game where players predict
// real-world questions, level up by being accurate, and the most accurate
// players become the jury that settles disputed outcomes.
//
// Lifecycle of a question:
//
//	Ask       a host posts a question, its resolution criteria, when
//	          forecasting closes and when the outcome can be reported.
//	Forecast  players give a probability (1-99%) until it closes.
//	Report    after the event, anyone reports YES / NO / INVALID and
//	          posts a GNOT deposit.
//	Challenge within the challenge window, anyone who disagrees posts an
//	          equal deposit; the question goes to the jury.
//	Vote      eligible jurors vote during the vote window.
//	Finalize  anyone settles it: forecasts are scored, deposits paid out.
//
// See score for how forecasts are graded.
package hall

import (
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Outcome of a question.
type Outcome int

const (
	None Outcome = iota
	Yes
	No
	Invalid
)

func (o Outcome) String() string {
	switch o {
	case Yes:
		return "YES"
	case No:
		return "NO"
	case Invalid:
		return "INVALID"
	}
	return "-"
}

func parseOutcome(s string) Outcome {
	switch s {
	case "yes", "YES", "Yes":
		return Yes
	case "no", "NO", "No":
		return No
	case "invalid", "INVALID", "Invalid":
		return Invalid
	}
	panic("outcome must be yes, no or invalid")
}

const (
	// MaxForecasters bounds the work Finalize does per question.
	MaxForecasters = 300
	// MaxJurors bounds the votes per dispute (odd, to make ties rarer).
	MaxJurors = 51
	// HistoryLen is how many scored forecasts a player page keeps.
	HistoryLen = 20
	// ScoreBatch is how many forecasts Finalize and each Score call grade.
	// Each costs about 2-3.5M gas on chain (more as the leaderboard grows,
	// logarithmically), so a batch stays well under typical wallet limits.
	ScoreBatch = 10

	maxTitle   = 140
	minTitle   = 10
	maxDetails = 2000
	minWindow  = 60 // seconds
)

// Params are the hall's rules. A question copies the deposit and windows
// when it is asked, so later changes never affect it.
type Params struct {
	Bond          int64 // ugnot deposit to report or challenge
	ChallengeSecs int64 // how long a report can be challenged
	VoteSecs      int64 // how long the jury can vote
	StaleSecs     int64 // a question nobody reports is annulled this long after ResolveAt
	JuryMinLevel  int   // level a player needs to judge
	RequireName   bool  // jurors need a registered gno.land username (sybil cost)
}

// Question is one forecasting question.
type Question struct {
	ID        int
	Title     string
	Details   string // resolution criteria; immutable
	Host      address
	CreatedAt int64
	CloseAt   int64 // forecasting closes
	ResolveAt int64 // earliest report

	Bond          int64
	ChallengeSecs int64
	VoteSecs      int64
	StaleSecs     int64

	forecasts avl.Tree // address -> int (percent)
	sumProb   int64

	Reporter   address
	Reported   Outcome
	ReportedAt int64

	Challenger   address
	Challenged   Outcome
	ChallengedAt int64

	votes avl.Tree // address -> Outcome

	Final   Outcome
	FinalAt int64
	Note    string // how it was settled

	// Scoring runs in batches after settlement (see Score), so settling and
	// paying deposits never depends on how many people forecast.
	scored     int    // forecasts scored so far
	scoreAfter string // last forecaster key scored
}

// needsScoring reports whether a settled question still has forecasts to score.
func (q *Question) needsScoring() bool {
	return (q.Final == Yes || q.Final == No) && q.scored < q.forecasts.Size()
}

// Player is a forecaster.
type Player struct {
	Addr      address
	Rating    int64 // sum of points; can go down
	Honor     int64 // +1 / -1 per report, challenge or jury vote on the right / wrong side
	Forecasts int   // questions forecast
	Scored    int   // forecasts that were scored
	History   []Result
}

// Result is one scored forecast.
type Result struct {
	QID     int
	Prob    int
	Outcome Outcome
	Points  int64
}

var (
	admin  address
	hosts  avl.Tree // address -> bool
	elders avl.Tree // address -> bool

	questions avl.Tree // qkey(id) -> *Question
	lastID    int
	players   avl.Tree // address -> *Player
	board     avl.Tree // ratingKey(rating)+address -> address, scored players only

	params = Params{
		Bond:          1_000_000, // 1 GNOT
		ChallengeSecs: 24 * 3600,
		VoteSecs:      48 * 3600,
		StaleSecs:     30 * 24 * 3600,
		JuryMinLevel:  3,
		RequireName:   true,
	}
)

func init() {
	admin = unsafe.OriginCaller()
	hosts.Set(admin.String(), true)
}

func now() int64 { return time.Now().Unix() }

func qkey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func getQuestion(id int) *Question {
	v := questions.Get(qkey(id))
	if v == nil {
		panic("no question #" + strconv.Itoa(id))
	}
	return v.(*Question)
}

func getPlayer(addr address) *Player {
	if v := players.Get(addr.String()); v != nil {
		return v.(*Player)
	}
	return nil
}

func mustPlayer(addr address) *Player {
	if p := getPlayer(addr); p != nil {
		return p
	}
	p := &Player{Addr: addr}
	players.Set(addr.String(), p)
	return p
}

// addRating scores a player and moves them in the leaderboard index,
// which holds only scored players (so unscored accounts cannot bloat it).
func addRating(p *Player, delta int64) {
	if p.Scored > 0 {
		board.Remove(ratingKey(p.Rating) + p.Addr.String())
	}
	p.Rating += delta
	board.Set(ratingKey(p.Rating)+p.Addr.String(), p.Addr)
}

// ratingKey maps a signed rating to a fixed-width string with the same
// order, so the board tree iterates by rating.
func ratingKey(r int64) string {
	u := uint64(r) ^ (1 << 63)
	s := strconv.FormatUint(u, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

// status is the question's current phase, for humans and bots.
func (q *Question) status(t int64) string {
	switch {
	case q.Final != None:
		if q.Final == Invalid {
			return "annulled"
		}
		return "final"
	case q.Challenger != "":
		return "disputed"
	case q.Reporter != "":
		return "reported"
	case t < q.CloseAt:
		return "open"
	case t < q.ResolveAt:
		return "closed"
	}
	return "awaiting report"
}

// crowd returns the mean forecast in percent (0 if none) and the count.
func (q *Question) crowd() (int, int) {
	n := q.forecasts.Size()
	if n == 0 {
		return 0, 0
	}
	return int((q.sumProb + int64(n)/2) / int64(n)), n
}
