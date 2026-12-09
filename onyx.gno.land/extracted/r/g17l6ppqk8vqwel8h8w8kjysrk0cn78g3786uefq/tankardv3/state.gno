// Package tankardv3 is Tankard's second realm: the Tavern Court.
//
// Anyone opens a market (posting a creator bond). When betting closes, anyone
// proposes the result by posting a bond. Undisputed proposals finalize after
// a challenge window; disputes post a counter-bond and go to the court (the
// barkeep). If nobody settles a market, it voids and every stake is
// refundable, so funds can never be stuck. Fees from the losing pool are
// shared between the creator, the proposer and the house.
package tankardv3

import (
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankard/pm"
)

// admin is the court. It rules on disputes and withdraws protocol fees. It
// cannot touch stakes: payouts go only to the addresses that earned them.
var admin = address("g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq")

const (
	CreatorBond   int64 = 1000000 // 1 GNOT, refunded on a real settlement
	ProposeBond   int64 = 1000000  // minimum first bond
	MaxProposeBond int64 = 10000000 // maximum first bond: bonds cannot price out challengers
	MaxClaims     = 3               // proposal + 2 counters, then the barkeep rules
	MinChallenge  int64 = 300     // seconds
	MaxChallenge  int64 = 7 * 86400
	VoidGrace     int64 = 7 * 86400  // after close with no proposal
	CourtGrace    int64 = 14 * 86400 // after a dispute with no ruling
	MaxNoteLen          = 280
	historyCap          = 120
	activityCap         = 60
)

// Phases of a market's settlement.
const (
	PhaseBetting = 0 // open for bets (before close), or closed awaiting a proposal
	PhaseClaims  = 1 // 1 to MaxClaims-1 claims on the table, each can be countered
	PhaseCourt   = 2 // MaxClaims reached: the barkeep rules
	PhaseFinal   = 3
)

// Step is one step of the escalation game: a proposal, or a counter-claim
// that must post exactly double the previous bond.
type Step struct {
	By      address
	Outcome int
	Bond    int64
	At      int64
	Note    string
}

// Settle is the settlement record that sits next to a pm.Market.
type Settle struct {
	Creator       address
	CreatorBond   int64
	ChallengeSecs int64
	Phase         int
	Claims        []Step
	Ruling        string
}

// Snap is one point of a market's odds history (pools per outcome).
type Snap struct {
	T     int64
	Pools []int64
}

// Event is one line of the global activity feed.
type Event struct {
	T    int64
	Kind string
	Mid  uint64
	Who  address
	Text string
}

var (
	markets       = map[uint64]*pm.Market{}
	settles       = map[uint64]*Settle{}
	history       = map[uint64][]Snap{}
	marketIDs     []uint64
	nextMarketID  = uint64(1)
	positions     = map[string]int64{} // mid|addr|outcome -> stake
	stakeTotals   = map[string]int64{} // mid|addr -> total stake
	seen          = map[string]bool{}  // mid|addr -> participated
	claimed       = map[string]bool{}  // mid|addr -> claimed
	participated  = map[address][]uint64{}
	allBettors    []address
	activity      []Event
	treasuryTotal int64
)

var (
	ErrNotAdmin      = errors.New("court: only the barkeep can rule")
	ErrAdminConflict = errors.New("court: the barkeep cannot bet or make claims")
	ErrBadCounter    = errors.New("court: a counter-claim must post exactly double the last bond")
	ErrNoSuchMarket  = errors.New("court: no such market")
	ErrSendOneCoin   = errors.New("court: send exactly one ugnot amount")
	ErrNothingClaim  = errors.New("court: nothing to claim")
	ErrAlreadyClaim  = errors.New("court: already claimed")
	ErrBadBond       = errors.New("court: bond too small")
	ErrBadChallenge  = errors.New("court: challenge window must be 5 minutes to 7 days")
	ErrNotClosed     = errors.New("court: market has not closed yet")
	ErrWrongPhase    = errors.New("court: market is not in the right phase for that")
	ErrWindowOver    = errors.New("court: challenge window is over")
	ErrWindowOpen    = errors.New("court: challenge window still open")
	ErrSelfDispute   = errors.New("court: the proposer cannot dispute their own proposal")
	ErrSameOutcome   = errors.New("court: dispute must name a different outcome")
	ErrTooEarlyVoid  = errors.New("court: market is not past its grace period")
	ErrNoteTooLong   = errors.New("court: note is too long")
	ErrEmptyTreasury = errors.New("court: treasury is empty")
)

func now() time.Time { return time.Now() }
func nowUnix() int64 { return time.Now().Unix() }

func itoa(v int64) string   { return strconv.FormatInt(v, 10) }
func uitoa(v uint64) string { return strconv.FormatUint(v, 10) }

func posKeyOf(mid uint64, addr address, outcome int) string {
	return uitoa(mid) + "|" + addr.String() + "|" + strconv.Itoa(outcome)
}
func stakeKeyOf(mid uint64, addr address) string { return uitoa(mid) + "|" + addr.String() }

func splitCsv(s string) []string {
	parts := strings.Split(s, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if p != "" {
			out = append(out, p)
		}
	}
	return out
}

func getMarket(mid uint64) *pm.Market {
	m := markets[mid]
	if m == nil {
		panic(ErrNoSuchMarket)
	}
	return m
}

func pushEvent(kind string, mid uint64, who address, text string) {
	activity = append(activity, Event{T: nowUnix(), Kind: kind, Mid: mid, Who: who, Text: text})
	if len(activity) > activityCap {
		activity = activity[len(activity)-activityCap:]
	}
}

func snapshot(mid uint64, m *pm.Market) {
	pools := make([]int64, len(m.Outcomes))
	for i, o := range m.Outcomes {
		pools[i] = o.Pool
	}
	h := append(history[mid], Snap{T: nowUnix(), Pools: pools})
	if len(h) > historyCap {
		h = h[len(h)-historyCap:]
	}
	history[mid] = h
}

func timeUnix(u int64) time.Time { return time.Unix(u, 0) }
