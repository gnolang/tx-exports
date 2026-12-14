// Package hall is Seerhall: a forecasting game where players predict
// real-world questions, level up by being accurate, and the most accurate
// players become the jury that settles disputed outcomes.
//
// # Lifecycle of a question
//
//	Ask       a host posts a question, its resolution criteria, when
//	          forecasting closes and when the outcome can be reported.
//	Forecast  players give a probability (1-99%) until it closes.
//	Report    after the event, anyone reports YES / NO / INVALID and
//	          posts a GNOT deposit.
//	Challenge within the challenge window, anyone who disagrees posts an
//	          equal deposit; the question goes to the jury.
//	Vote      eligible jurors vote during the vote window.
//	Finalize  anyone settles it: deposits are paid out and the first
//	          ScoreBatch forecasts are scored.
//	Score     anyone grades the next ScoreBatch forecasts, until all are.
//
// Nothing happens in the background: every phase is derived from the
// clock (see Question.status), and whoever calls Finalize after a window
// ends moves the question forward.
//
// # Roles
//
//	admin   the deployer (transferable): appoints hosts and elders, sets
//	        the rules for questions asked from then on.
//	host    asks questions; cannot forecast on its own questions.
//	player  anyone: forecasts, reports, challenges, finalizes, scores.
//	juror   an elder, or a player at Params.JuryMinLevel or above with
//	        non-negative honor (and a username if Params.RequireName),
//	        who did not take part in the question. See CanJudge.
//
// # Money
//
// The only coins the realm holds are report and challenge deposits. They
// are accepted only from a direct wallet call, for the exact amount (see
// takeBond), and paid out once, by Finalize (see judge). Every other
// function rejects coins (see noCoins).
//
// # Files
//
//	hall.gno     types, state, limits, the leaderboard index
//	play.gno     Ask, Forecast
//	resolve.gno  Report, Challenge, Vote, CanJudge, Finalize, Score, payouts
//	admin.gno    hosts, elders, parameters, admin transfer
//	api.gno      read-only queries for agents and other realms
//	render.gno   the gnoweb pages
//
// See gno.land/p/g10y4q0lhfkynwmnsg5vwme0558l38ez94t39epw/seerhall/score for how forecasts are graded and how a
// rating becomes a level.
package hall

import (
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Outcome of a question, as reported, challenged, voted or settled.
type Outcome int

const (
	// None means not decided yet (the zero value).
	None Outcome = iota
	// Yes: the event in the question happened.
	Yes
	// No: the event did not happen.
	No
	// Invalid: the question could not be resolved as written (ambiguous
	// criteria, the source disappeared, ...). Invalid questions are
	// annulled and not scored.
	Invalid
)

// String returns "YES", "NO", "INVALID", or "-" for None.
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

// parseOutcome reads a user-supplied outcome ("yes", "no" or "invalid",
// in lower, upper or title case). It panics on anything else, so None can
// never be reported or voted.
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

// init runs once, when the realm is deployed: the deployer becomes the
// admin and the first host.
func init() {
	admin = unsafe.OriginCaller()
	hosts.Set(admin.String(), true)
}

// now is the current block time in Unix seconds.
func now() int64 { return time.Now().Unix() }

// qkey is the questions tree key for an id: zero-padded to 10 digits, so
// the tree iterates in numeric order (and ReverseIterate is newest first).
func qkey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

// getQuestion returns question id, or panics if there is none.
func getQuestion(id int) *Question {
	v := questions.Get(qkey(id))
	if v == nil {
		panic("no question #" + strconv.Itoa(id))
	}
	return v.(*Question)
}

// getPlayer returns addr's player record, or nil if addr never played.
func getPlayer(addr address) *Player {
	if v := players.Get(addr.String()); v != nil {
		return v.(*Player)
	}
	return nil
}

// mustPlayer returns addr's player record, creating it if needed. A new
// record is not added to the leaderboard until it is first scored.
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
