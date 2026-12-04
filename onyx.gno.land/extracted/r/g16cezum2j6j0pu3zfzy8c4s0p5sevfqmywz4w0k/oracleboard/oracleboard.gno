// Package oracleboard implements a minimal binary prediction market realm.
//
// Markets are created with a question and a unix-second deadline. Anyone can
// stake a declared ugnot amount on Yes or No before the deadline. The market
// creator resolves it once the deadline has passed, and winners claim a
// pro-rata share of the recorded pool.
//
// V1 is an accounting demo: stakes are recorded positions, not real coin
// custody. Claim() computes and records payouts but does not move coins.
package oracleboard

import (
	"strconv"
	"time"
)

const maxInt64 = int64(1<<63 - 1)

// Position is a single address's recorded stake in one market.
type Position struct {
	YesAmount int64
	NoAmount  int64
}

// Market is one binary prediction market.
type Market struct {
	ID        int
	Question  string
	Creator   address
	Deadline  int64
	Resolved  bool
	Outcome   bool
	TotalYes  int64
	TotalNo   int64
	Positions map[address]*Position
	Claimed   map[address]bool
}

// markets is the sequential market store: markets[0] has ID 1.
var markets []*Market

// CreateMarket creates a new market and returns its ID (starting at 1).
// The deadline is a unix timestamp and must be in the future.
func CreateMarket(cur realm, question string, deadline int64) int {
	if question == "" {
		panic("question must not be empty")
	}
	now := time.Now().Unix()
	if deadline <= now {
		panic("deadline must be in the future")
	}

	creator := cur.Previous().Address()
	id := len(markets) + 1
	markets = append(markets, &Market{
		ID:        id,
		Question:  question,
		Creator:   creator,
		Deadline:  deadline,
		Positions: make(map[address]*Position),
		Claimed:   make(map[address]bool),
	})
	return id
}

// Stake records the caller's declared ugnot stake on one side of a market.
//
// No coins are transferred or held by the realm in v1; the amount is only
// accounted in the market pool and the caller's position.
func Stake(cur realm, marketID int, sideYes bool, amount int64) {
	m := getMarket(marketID)
	if m.Resolved {
		panic("market already resolved")
	}
	if time.Now().Unix() >= m.Deadline {
		panic("market deadline has passed")
	}
	if amount <= 0 {
		panic("stake amount must be positive")
	}

	// Keep the recorded pools within int64 range.
	if sideYes {
		if amount > maxInt64-m.TotalYes {
			panic("yes pool overflow")
		}
	} else {
		if amount > maxInt64-m.TotalNo {
			panic("no pool overflow")
		}
	}

	caller := cur.Previous().Address()
	pos := m.Positions[caller]
	if pos == nil {
		pos = &Position{}
		m.Positions[caller] = pos
	}

	if sideYes {
		pos.YesAmount += amount
		m.TotalYes += amount
	} else {
		pos.NoAmount += amount
		m.TotalNo += amount
	}
}

// Resolve finalizes a market. Only the creator may resolve, only at or after
// the deadline, and only once.
func Resolve(cur realm, marketID int, outcome bool) {
	m := getMarket(marketID)
	if cur.Previous().Address() != m.Creator {
		panic("only the market creator can resolve")
	}
	if m.Resolved {
		panic("market already resolved")
	}
	if time.Now().Unix() < m.Deadline {
		panic("market deadline has not passed")
	}

	m.Resolved = true
	m.Outcome = outcome
}

// Claim records and returns the caller's payout for a resolved market.
//
// The payout is winningStake * totalPool / winningPool using integer division;
// any rounding remainder stays unaccounted. Losers receive 0. A claim can be
// made at most once per address per market.
func Claim(cur realm, marketID int) int64 {
	m := getMarket(marketID)
	if !m.Resolved {
		panic("market not resolved yet")
	}

	caller := cur.Previous().Address()
	if m.Claimed[caller] {
		panic("already claimed")
	}

	pos := m.Positions[caller]
	if pos == nil {
		panic("no position in this market")
	}
	m.Claimed[caller] = true

	var winningStake, winningPool int64
	if m.Outcome {
		winningStake = pos.YesAmount
		winningPool = m.TotalYes
	} else {
		winningStake = pos.NoAmount
		winningPool = m.TotalNo
	}
	if winningStake == 0 || winningPool == 0 {
		return 0
	}

	totalPool := m.TotalYes + m.TotalNo
	// winningStake <= winningPool, so the product cannot exceed maxInt64
	// whenever totalPool itself fits, but guard anyway.
	if totalPool > 0 && winningStake > maxInt64/totalPool {
		panic("payout overflow")
	}
	return winningStake * totalPool / winningPool
}

// Render is the gnoweb view. An empty path lists every market; a path holding
// a market ID shows that market's details.
func Render(path string) string {
	if path == "" {
		return renderList()
	}

	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(markets) {
		return "# Oracle Board\n\nMarket not found: " + path + "\n"
	}
	return renderMarket(markets[id-1])
}

func renderList() string {
	out := "# Fatelez Oracle Board\n\n"
	if len(markets) == 0 {
		return out + "No markets yet.\n"
	}

	for _, m := range markets {
		out += "## Market " + strconv.Itoa(m.ID) + ": " + m.Question + "\n\n"
		out += "Yes: " + strconv.FormatInt(m.TotalYes, 10) + " ugnot"
		out += " | No: " + strconv.FormatInt(m.TotalNo, 10) + " ugnot"
		out += " | " + status(m) + "\n\n"
	}
	return out
}

func renderMarket(m *Market) string {
	out := "# Market " + strconv.Itoa(m.ID) + "\n\n"
	out += "**Question:** " + m.Question + "\n\n"
	out += "**Creator:** " + m.Creator.String() + "\n\n"
	out += "**Deadline:** " + time.Unix(m.Deadline, 0).UTC().Format("2006-01-02 15:04:05 UTC") + "\n\n"
	out += "**Yes pool:** " + strconv.FormatInt(m.TotalYes, 10) + " ugnot\n\n"
	out += "**No pool:** " + strconv.FormatInt(m.TotalNo, 10) + " ugnot\n\n"
	out += "**Total pool:** " + strconv.FormatInt(m.TotalYes+m.TotalNo, 10) + " ugnot\n\n"
	out += "**Status:** " + status(m) + "\n"
	return out
}

func status(m *Market) string {
	if !m.Resolved {
		return "open"
	}
	if m.Outcome {
		return "resolved: YES"
	}
	return "resolved: NO"
}

func getMarket(id int) *Market {
	if id < 1 || id > len(markets) {
		panic("unknown market")
	}
	return markets[id-1]
}
