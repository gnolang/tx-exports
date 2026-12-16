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
	"chain/runtime/unsafe"
	"strconv"
	"strings"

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
	OpenMarket int // id of the market awaiting this game's next move, or 0
	// The two newest markets live in the game itself: Cur (open, or the
	// last one) and Prev (for the reveal). A market nobody bets on is never
	// stored anywhere else, so it costs no storage deposit of its own.
	Cur, Prev *Market
	Saved     []int  // ids of this game's markets in the saved tree (they took bets)
	Hist      string // one entry per finished market, see histEntry
	HistN     int
	CreatedAt int64
}

type Outcome struct {
	SAN string
	UCI string // "" for Other
}

// Stake and Market keep per-outcome numbers in plain fields, not arrays:
// on chain every array (and every struct inside one) is a separately
// stored object, and storage deposit is paid per byte. Plain fields cut a
// market's footprint by more than half and a bet's by about a third.
type Stake struct {
	Bettor         address
	A0, A1, A2, A3 int64 // staked per outcome; use amt/addAmt
	Total          int64
	Payout         int64 // set at resolution (or void)
	Claimed        bool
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
	// Outcomes packed as "SAN~UCI|SAN~UCI|...|Other~" (clean() never lets
	// '~' or '|' through); decoded by outcomes(). Pools per outcome in
	// plain fields; use pool/addPool. See the note on Stake.
	Outs           string
	NumOuts        int
	P0, P1, P2, P3 int64
	FeeBps         int64 // fee fixed at open
	OpenedAt       int64
	OpenedHeight   int64
	CloseAt        int64
	Status         string
	ReportedUCI    string
	ReportedSAN    string
	ReportedAt     int64
	PlayedAt       int64 // when the move was played, as the relayer saw it (<= ReportedAt)
	Winner         int   // outcome index, -1 until reported
	DisputeUntil   int64
	Dispute        *DisputeInfo
	Stakes         []Stake // insertion order, len <= MaxBettorsPerMarket
	Refund         bool    // settled as a full refund (nobody on winner, or voided)
	Distributed    int64   // sum of payouts assigned
	Paid           int64   // sum of payouts claimed
	PayCursor      int     // Payout has handled Stakes[:PayCursor]
	Saved          bool    // in the saved tree (it took a bet or a dispute bond)
	Final          bool    // settled and written to the game history
	Dust           int64
	VoidReason     string
	ResolvedAt     int64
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
	params     = Params{
		BetWindowSec:     30,
		DisputeWindowSec: 600,
		MinBet:           100_000,    // 0.1 GNOT
		MaxBet:           10_000_000, // 10 GNOT
		DisputeBond:      1_000_000,  // 1 GNOT
		DefaultStartPly:  16,
		FeeBps:           0,
	}

	games avl.Tree // id key -> *Game
	// Markets that took money (a bet or a dispute bond), until they are
	// settled and fully paid; then the relayer deletes them (prune), which
	// releases their storage deposit. History lives on in Game.Hist and in
	// the chain's events.
	saved   avl.Tree // key(id) -> *Market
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

// findMarket looks a market up: saved ones by id, the others in the slots
// of recent games (an unsaved market is always one of its game's two).
func findMarket(id int) *Market {
	if id < 1 || id > lastMarketID {
		return nil
	}
	if v := saved.Get(key(id)); v != nil {
		return v.(*Market)
	}
	var found *Market
	n := 0
	games.ReverseIterate("", "", func(_ string, v any) bool {
		g := v.(*Game)
		if g.Cur != nil && g.Cur.ID == id {
			found = g.Cur
		} else if g.Prev != nil && g.Prev.ID == id {
			found = g.Prev
		}
		n++
		return found != nil || n >= 50
	})
	return found
}

func hasMarket(id int) bool { return findMarket(id) != nil }

func getMarket(id int) *Market {
	m := findMarket(id)
	if m == nil {
		panic("kibitz: market " + strconv.Itoa(id) + " not found (settled markets are kept as game history)")
	}
	return m
}

// HistItem is one finished market, decoded from Game.Hist.
type HistItem struct {
	ID, Ply    int
	SAN        string
	ReportedAt int64
	Winner     int
	Voided     bool
	Refund     bool
	Bettors    int
	Outs       []string // SANs, only for markets that took bets
	Pools      []int64
}

func (g *Game) history() []HistItem {
	if g.Hist == "" {
		return nil
	}
	entries := strings.Split(g.Hist, "|")
	out := make([]HistItem, 0, len(entries))
	for _, e := range entries {
		f := strings.Split(e, "~")
		if len(f) < 9 {
			continue
		}
		h := HistItem{SAN: f[2], Voided: f[5] == "v", Refund: f[6] == "1"}
		h.ID, _ = strconv.Atoi(f[0])
		h.Ply, _ = strconv.Atoi(f[1])
		h.ReportedAt, _ = strconv.ParseInt(f[3], 10, 64)
		h.Winner, _ = strconv.Atoi(f[4])
		h.Bettors, _ = strconv.Atoi(f[7])
		if f[8] != "" {
			for _, p := range strings.Split(f[8], "^") {
				sp := strings.SplitN(p, "`", 2)
				h.Outs = append(h.Outs, sp[0])
				var v int64
				if len(sp) == 2 {
					v, _ = strconv.ParseInt(sp[1], 10, 64)
				}
				h.Pools = append(h.Pools, v)
			}
		}
		out = append(out, h)
	}
	return out
}

func (h HistItem) total() int64 {
	var t int64
	for _, p := range h.Pools {
		t += p
	}
	return t
}

// save keeps a market beyond its game's slots: called before it takes money.
func save(m *Market) {
	if m.Saved {
		return
	}
	m.Saved = true
	saved.Set(key(m.ID), m)
	g := getGame(m.GameID)
	g.Saved = append(g.Saved, m.ID)
}

// recentMarkets calls f on up to n saved markets, newest first, until f
// returns true.
func recentMarkets(n int, f func(m *Market) bool) {
	i := 0
	saved.ReverseIterate("", "", func(_ string, v any) bool {
		i++
		return f(v.(*Market)) || i >= n
	})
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

func (m *Market) outcomes() []Outcome {
	parts := strings.Split(m.Outs, "|")
	out := make([]Outcome, len(parts))
	for i, p := range parts {
		su := strings.SplitN(p, "~", 2)
		out[i].SAN = su[0]
		if len(su) == 2 {
			out[i].UCI = su[1]
		}
	}
	return out
}

func packOutcomes(os []Outcome) string {
	parts := make([]string, len(os))
	for i, o := range os {
		parts[i] = o.SAN + "~" + o.UCI
	}
	return strings.Join(parts, "|")
}

// field returns a pointer to the i-th of four per-outcome fields.
func field(i int, a, b, c, d *int64) *int64 {
	switch i {
	case 0:
		return a
	case 1:
		return b
	case 2:
		return c
	case 3:
		return d
	}
	panic("kibitz: outcome index out of range")
}

func (m *Market) pool(i int) int64       { return *field(i, &m.P0, &m.P1, &m.P2, &m.P3) }
func (m *Market) addPool(i int, v int64) { *field(i, &m.P0, &m.P1, &m.P2, &m.P3) += v }
func (s *Stake) amt(i int) int64         { return *field(i, &s.A0, &s.A1, &s.A2, &s.A3) }
func (s *Stake) addAmt(i int, v int64)   { *field(i, &s.A0, &s.A1, &s.A2, &s.A3) += v }

// book rebuilds the parimutuel pool from the stored per-outcome stakes.
// The pool lives only in memory; the market stores plain integers.
func (m *Market) book() *pool.Pool {
	p, err := pool.New(m.NumOuts, m.FeeBps)
	if err != nil {
		panic("kibitz: " + err.Error())
	}
	for i := 0; i < m.NumOuts; i++ {
		if m.pool(i) > 0 {
			if err := p.Add(i, m.pool(i)); err != nil {
				panic("kibitz: " + err.Error())
			}
		}
	}
	return p
}
