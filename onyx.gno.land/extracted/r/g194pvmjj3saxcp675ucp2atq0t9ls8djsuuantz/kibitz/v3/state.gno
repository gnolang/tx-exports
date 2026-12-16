// Package kibitz runs per-move prediction markets on live and replayed
// chess games. For every ply, spectators bet on the next move: the top 3
// engine candidates or "Other". A relayer reports each real move; the realm
// checks it is legal on-chain (gno.land/p/.../kibitz/chess), settles the
// market parimutuel-style (gno.land/p/.../kibitz/pool), and winners claim.
//
// Trust model (see README): the relayer is trusted to report the real move,
// but it cannot report an illegal one, cannot report before the betting
// window closes without voiding the market (anti-front-running), and every
// report is open to a bonded dispute during a dispute window, decided by
// the admin.
package kibitz

import (
	"strings"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g194pvmjj3saxcp675ucp2atq0t9ls8djsuuantz/kibitz/chess"
	"gno.land/p/g194pvmjj3saxcp675ucp2atq0t9ls8djsuuantz/kibitz/pool"
	"gno.land/p/nt/avl/v0"
)

const (
	denom = "ugnot"

	// MaxCandidates is the number of named moves per market; "Other" is
	// added as the last outcome.
	MaxCandidates = 3
	// MaxBettorsPerMarket bounds the settlement loop in Resolve (no
	// unbounded loops over user-controlled sets in one transaction).
	MaxBettorsPerMarket = 100
	reasonMaxLen        = 140
	nameMaxLen          = 24
	labelMaxLen         = 80
	auditKeep           = 500 // newest audit entries kept on chain
)

// Market statuses. "Locked" is not stored: an open market whose betting
// window has passed is shown as locked.
const (
	StatusOpen     = "open"
	StatusReported = "reported"
	StatusDisputed = "disputed"
	StatusResolved = "resolved"
	StatusVoided   = "voided"
)

// Game statuses.
const (
	GameLive     = "live"
	GameFinished = "finished"
)

// Params are admin-tunable. Times are in seconds, amounts in ugnot.
type Params struct {
	BetWindowSec     int64 // betting stays open this long after a market opens
	DisputeWindowSec int64 // a reported move can be disputed this long
	MinBet           int64
	MaxBet           int64 // per Bet call
	DisputeBond      int64
	DefaultStartPly  int // first ply that gets a market (skip book moves)
	FeeBps           int64
}

type Game struct {
	ID         int
	Label      string
	Mode       string // "live" or "replay"
	White      string
	Black      string
	Pos        chess.Position
	FEN        string // cached EncodeFEN of Pos
	Ply        int    // plies played so far
	StartPly   int
	WindowSec  int64 // betting window for this game's markets
	Status     string
	Result     string
	LastUCI    string
	LastSAN    string
	Markets    []int // market ids, in ply order
	OpenMarket int   // id of the market awaiting this game's next move, or 0
	CreatedAt  int64
}

type Outcome struct {
	SAN string
	UCI string // "" for Other
}

type Stake struct {
	Bettor  address
	Amounts [MaxCandidates + 1]int64 // per outcome (fixed array: one fewer stored object)
	Total   int64
	Payout  int64 // set at resolution (or void)
	Claimed bool
}

type DisputeInfo struct {
	By      address
	UCI     string
	Bond    int64
	At      int64
	Decided bool
	Upheld  bool
}

type Market struct {
	ID          int
	GameID      int
	Ply         int // the ply being predicted (1-based)
	FEN         string
	WhiteToMove bool
	// Outcomes and pools are fixed arrays stored inline in the market:
	// every separately stored object costs storage deposit on chain.
	Outs         [MaxCandidates + 1]Outcome
	NumOuts      int
	Pools        [MaxCandidates + 1]int64 // ugnot staked per outcome
	FeeBps       int64                    // fee fixed at open
	OpenedAt     int64
	OpenedHeight int64
	CloseAt      int64
	Status       string
	ReportedUCI  string
	ReportedSAN  string
	ReportedAt   int64
	PlayedAt     int64 // when the move was played, as the relayer saw it (<= ReportedAt)
	Winner       int // outcome index, -1 until reported
	DisputeUntil int64
	Dispute      *DisputeInfo
	Stakes       []Stake // insertion order, len <= MaxBettorsPerMarket
	Refund       bool    // settled as a full refund (nobody on winner, or voided)
	Distributed  int64   // sum of payouts assigned
	Paid         int64   // sum of payouts claimed
	PayCursor    int     // Payout has handled Stakes[:PayCursor]
	Dust         int64
	VoidReason   string
	ResolvedAt   int64
}

type Player struct {
	Addr   address
	Name   string
	Staked int64 // total staked in settled markets
	PnL    int64 // realized: payouts - stakes, over settled markets
	Bets   int
	Wins   int // settled markets where they backed the winner
}

var (
	admin   address
	relayer address
	paused  bool
	// replayBets lets people bet on replayed games. On for testnets (so the
	// app is playable any time); the admin turns it off on mainnet, where
	// real money only goes on live games.
	replayBets = true
	params  = Params{
		BetWindowSec:     30,
		DisputeWindowSec: 600,
		MinBet:           100_000,    // 0.1 GNOT
		MaxBet:           10_000_000, // 10 GNOT
		DisputeBond:      1_000_000,  // 1 GNOT
		DefaultStartPly:  16,
		FeeBps:           0,
	}

	games   avl.Tree // id key -> *Game
	markets avl.Tree // id key -> *Market
	players avl.Tree // address string -> *Player
	audit   avl.Tree // seq key -> string

	lastGameID   int
	lastMarketID int
	auditSeq     int

	totalDust      int64 // rounding remainders, kept in the realm, shown in Render
	forfeitedBonds int64 // bonds of rejected disputes, kept in the realm
)

// defaultAdmin is the Kibitz deployer key on onyx-1. It is only used if the
// realm is initialised without an origin caller (e.g. in filetests), so the
// admin role is never left empty.
const defaultAdmin = address("g194pvmjj3saxcp675ucp2atq0t9ls8djsuuantz")

func init() {
	// The deployer administers the realm and starts as relayer too.
	admin = unsafe.OriginCaller()
	if !admin.IsValid() {
		admin = defaultAdmin
	}
	relayer = admin
	realmLink = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

// key formats an id so avl iteration order equals numeric order.
func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func getGame(id int) *Game {
	v := games.Get(key(id))
	if v == nil {
		panic("kibitz: game " + strconv.Itoa(id) + " not found")
	}
	return v.(*Game)
}

func getMarket(id int) *Market {
	v := markets.Get(key(id))
	if v == nil {
		panic("kibitz: market " + strconv.Itoa(id) + " not found")
	}
	return v.(*Market)
}

func getPlayer(a address) *Player {
	v := players.Get(a.String())
	if v == nil {
		p := &Player{Addr: a}
		players.Set(a.String(), p)
		return p
	}
	return v.(*Player)
}

// stake finds a bettor's stake (linear scan, bounded by MaxBettorsPerMarket).
func (m *Market) stake(a address) *Stake {
	for i := range m.Stakes {
		if m.Stakes[i].Bettor == a {
			return &m.Stakes[i]
		}
	}
	return nil
}

func (m *Market) outcomes() []Outcome { return m.Outs[:m.NumOuts] }

// book rebuilds the parimutuel pool from the stored per-outcome stakes.
// The pool lives only in memory; the market stores plain integers.
func (m *Market) book() *pool.Pool {
	p, err := pool.New(m.NumOuts, m.FeeBps)
	if err != nil {
		panic("kibitz: " + err.Error())
	}
	for i := 0; i < m.NumOuts; i++ {
		if m.Pools[i] > 0 {
			if err := p.Add(i, m.Pools[i]); err != nil {
				panic("kibitz: " + err.Error())
			}
		}
	}
	return p
}
