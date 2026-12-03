// Package clarity is a binary (Yes/No) prediction market.
//
// Model: pool-share (parimutuel). Stakes on each side form a pool; after
// resolution the winning side splits the TOTAL pool pro rata. There is no
// admin, no fee and no minting: the realm can never owe more than it holds.
//
// Lifecycle (derived from the clock, never stored, so it cannot drift):
//
//	open      now <  EndTime                      buying allowed
//	awaiting  EndTime <= now < EndTime+Grace      only the resolver may resolve
//	resolved  resolver recorded an outcome        winners claim
//	void      grace expired, never resolved       everyone reclaims their stake
package clarity

import (
	"chain/banker"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g10wnkk4sc2y6ezan0q935vphqe2kunyhmw6echf/odds"
)

const (
	MinStake     uint64 = 1_000_000 // 1 GNOT, in ugnot
	MinDuration         = 10 * time.Minute
	MaxDuration         = 365 * 24 * time.Hour
	ResolveGrace        = 7 * 24 * time.Hour

	maxTitle  = 120
	maxDesc   = 1000
	maxTag    = 24
	maxNote   = 280
	maxTrades = 50 // recent trades kept per market for the activity feed
)

// State is the derived lifecycle phase of a market.
type State string

const (
	StateOpen     State = "open"
	StateAwaiting State = "awaiting"
	StateResolved State = "resolved"
	StateVoid     State = "void"
)

// Side is a Yes/No outcome or trade direction.
type Side uint8

const (
	SideNone Side = iota
	SideYes
	SideNo
)

func (s Side) String() string {
	switch s {
	case SideYes:
		return "yes"
	case SideNo:
		return "no"
	}
	return "none"
}

// Position is one trader's stake in one market.
type Position struct {
	Yes     uint64
	No      uint64
	Claimed bool
}

// Trade is one entry of the per-market activity feed.
type Trade struct {
	Trader address
	Side   Side
	Amount uint64
	At     time.Time
}

// Market is a single binary question.
type Market struct {
	ID          uint64
	Title       string
	Description string
	Category    string
	Note        string
	Creator     address
	Resolver    address
	CreatedAt   time.Time
	EndTime     time.Time
	ResolvedAt  time.Time
	YesPool     uint64
	NoPool      uint64
	Outcome     Side // SideNone until resolved
	Traders     uint64

	positions *avl.Tree // address -> *Position
	trades    []Trade   // newest last, capped at maxTrades
}

var (
	markets     []*Market   // index = ID-1
	userMarkets = avl.NewTree() // address -> []uint64
	totalVolume uint64
)

// ---------- Derived views on state ----------

func (m *Market) Total() uint64 { return m.YesPool + m.NoPool }

func (m *Market) YesBps() uint64 { return odds.YesBps(m.YesPool, m.NoPool) }

func (m *Market) State(t time.Time) State {
	switch {
	case m.Outcome != SideNone:
		return StateResolved
	case t.Before(m.EndTime):
		return StateOpen
	case t.Before(m.EndTime.Add(ResolveGrace)):
		return StateAwaiting
	default:
		return StateVoid
	}
}

func (m *Market) position(who address) *Position {
	raw := m.positions.Get(string(who))
	if raw == nil {
		return nil
	}
	return raw.(*Position)
}

// payoutFor is the single source of truth for what a position can claim now.
// Both Claim and the read-only views use it, so the UI can never disagree with
// the realm.
func (m *Market) payoutFor(p *Position, t time.Time) uint64 {
	if p == nil || p.Claimed {
		return 0
	}
	switch m.State(t) {
	case StateResolved:
		stake, winPool := p.Yes, m.YesPool
		if m.Outcome == SideNo {
			stake, winPool = p.No, m.NoPool
		}
		if winPool == 0 {
			return p.Yes + p.No // nobody backed the winner: refund everyone
		}
		if stake == 0 {
			return 0
		}
		return odds.Payout(stake, winPool, m.Total())
	case StateVoid:
		return p.Yes + p.No
	}
	return 0
}

func mustMarket(id uint64) *Market {
	if id == 0 || id > uint64(len(markets)) {
		panic("market not found")
	}
	return markets[id-1]
}

// ---------- Public entrypoints ----------

// CreateMarket opens a new binary market and returns its ID.
// endUnix is the end time in unix seconds. resolver may be empty, in which
// case the creator resolves.
func CreateMarket(cur realm, title, description, category, note string, endUnix int64, resolver string) uint64 {
	title = strings.TrimSpace(title)
	description = strings.TrimSpace(description)
	category = strings.ToLower(strings.TrimSpace(category))
	note = strings.TrimSpace(note)

	if title == "" || len(title) > maxTitle {
		panic("title must be 1-" + strconv.Itoa(maxTitle) + " characters")
	}
	if len(description) > maxDesc {
		panic("description too long")
	}
	if len(category) > maxTag {
		panic("category too long")
	}
	if len(note) > maxNote {
		panic("note too long")
	}

	t := now()
	end := time.Unix(endUnix, 0)
	if end.Before(t.Add(MinDuration)) {
		panic("end time must be at least 10 minutes from now")
	}
	if end.After(t.Add(MaxDuration)) {
		panic("end time must be within one year")
	}

	creator := caller()
	res := creator
	if resolver != "" {
		res = address(resolver)
		if !res.IsValid() {
			panic("invalid resolver address")
		}
	}

	id := uint64(len(markets)) + 1
	markets = append(markets, &Market{
		ID: id, Title: title, Description: description, Category: category, Note: note,
		Creator: creator, Resolver: res, CreatedAt: t, EndTime: end,
		positions: avl.NewTree(),
	})
	emit("MarketCreated", "id", u(id), "creator", string(creator), "resolver", string(res))
	return id
}

// BuyYes stakes the attached ugnot on Yes.
func BuyYes(cur realm, id uint64) { buy(id, SideYes) }

// BuyNo stakes the attached ugnot on No.
func BuyNo(cur realm, id uint64) { buy(id, SideNo) }

func buy(id uint64, side Side) {
	requireUserCall()
	m := mustMarket(id)
	t := now()
	if m.State(t) != StateOpen {
		panic("market is not open for trading")
	}
	amt := sentUgnot()
	if amt < MinStake {
		panic("minimum stake is 1 GNOT")
	}

	who := caller()
	p := m.position(who)
	if p == nil {
		p = &Position{}
		m.positions.Set(string(who), p)
		m.Traders++
		trackUser(who, id)
	}
	if side == SideYes {
		p.Yes += amt
		m.YesPool += amt
	} else {
		p.No += amt
		m.NoPool += amt
	}
	totalVolume += amt

	m.trades = append(m.trades, Trade{Trader: who, Side: side, Amount: amt, At: t})
	if len(m.trades) > maxTrades {
		m.trades = m.trades[1:]
	}
	emit("Buy", "id", u(id), "side", side.String(), "amount", u(amt), "trader", string(who))
}

// Resolve records the outcome. Only the designated resolver, only after the
// end time, and only within the grace window.
func Resolve(cur realm, id uint64, yes bool) {
	m := mustMarket(id)
	if caller() != m.Resolver {
		panic("only the resolver can resolve this market")
	}
	t := now()
	if m.State(t) != StateAwaiting {
		panic("market is not awaiting resolution")
	}
	m.Outcome = SideNo
	if yes {
		m.Outcome = SideYes
	}
	m.ResolvedAt = t
	emit("Resolved", "id", u(id), "outcome", m.Outcome.String(), "resolver", string(m.Resolver))
}

// Claim pays out the caller: winnings if resolved, a full refund if void (or
// if nobody backed the winning side). Returns the amount paid in ugnot.
func Claim(cur realm, id uint64) uint64 {
	m := mustMarket(id)
	who := caller()
	t := now()

	s := m.State(t)
	if s != StateResolved && s != StateVoid {
		panic("market is not settled yet")
	}
	p := m.position(who)
	amt := m.payoutFor(p, t)
	if amt == 0 {
		panic("nothing to claim")
	}

	p.Claimed = true // effects before interaction

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), who, coins(amt))

	emit("Claimed", "id", u(id), "amount", u(amt), "trader", string(who))
	return amt
}

// ---------- Helpers ----------

func trackUser(who address, id uint64) {
	var ids []uint64
	if raw := userMarkets.Get(string(who)); raw != nil {
		ids = raw.([]uint64)
	}
	userMarkets.Set(string(who), append(ids, id))
}

func u(n uint64) string { return strconv.FormatUint(n, 10) }

func i(n int64) string { return strconv.FormatInt(n, 10) }
