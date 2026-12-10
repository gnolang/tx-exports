// Package stratboard is a public track record for trading strategies.
//
// A strategy is published with its backtest returns. After that, only new
// "live" returns can be appended, each stamped with the block height, and the
// board compares backtest and live results side by side. A backtest can be
// tuned until it looks perfect; a live record on-chain cannot be rewritten.
package stratboard2

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g10w3xps42kwrzuygz4uy4qewhp0sqlwyd7d6t26/metrics"
)

const (
	MaxBacktestPeriods = 2000
	MaxLivePeriods     = 2000
	MaxAppendPerCall   = 366
	MaxNameLen         = 64
	MaxTextLen         = 600
	MaxEndorsements    = 10000
)

// Strategy is one published strategy and its record.
type Strategy struct {
	ID             string
	Author         address
	Name           string
	Market         string
	Notes          string
	DataHash       string
	PeriodsPerYear int
	Backtest       []int // returns in bp, as published
	Live           []int // returns in bp, appended after publication
	LiveHeights    []int64
	PublishedAt    int64 // block height
	Endorsers      *avl.Tree
}

var (
	lastID     int
	strategies = avl.NewTree() // id -> *Strategy
	byAuthor   = avl.NewTree() // address -> []string ids
)

// Publish records a new strategy with its backtest returns (basis points per
// period, comma separated) and returns its id.
// periodsPerYear: 365 for daily crypto, 252 for daily stocks, 52 weekly, 12 monthly.
// dataHash is optional: e.g. the sha256 of the price data used, so others can
// check the backtest against the same data.
func Publish(cur realm, name, market string, periodsPerYear int, backtestReturns, dataHash, notes string) string {
	author := cur.Previous().Address()
	name = strings.TrimSpace(name)
	if name == "" || len(name) > MaxNameLen {
		panic("name is required and must be at most 64 characters")
	}
	if len(market) > MaxNameLen || len(dataHash) > 128 || len(notes) > MaxTextLen {
		panic("market, data hash or notes too long")
	}
	if periodsPerYear < 1 || periodsPerYear > 365*24 {
		panic("periodsPerYear must be between 1 and 8760")
	}
	rets, err := metrics.ParseReturns(backtestReturns, MaxBacktestPeriods)
	if err != nil {
		panic(err.Error())
	}
	if len(rets) < 2 {
		panic("a backtest needs at least 2 periods")
	}

	lastID++
	id := strconv.Itoa(lastID)
	s := &Strategy{
		ID:             id,
		Author:         author,
		Name:           name,
		Market:         strings.TrimSpace(market),
		Notes:          strings.TrimSpace(notes),
		DataHash:       strings.TrimSpace(dataHash),
		PeriodsPerYear: periodsPerYear,
		Backtest:       rets,
		PublishedAt:    runtime.ChainHeight(),
		Endorsers:      avl.NewTree(),
	}
	strategies.Set(id, s)

	var mine []string
	if byAuthor.Has(author.String()) {
		mine = byAuthor.Get(author.String()).([]string)
	}
	byAuthor.Set(author.String(), append(mine, id))

	chain.Emit("StrategyPublished", "id", id, "author", author.String(), "name", name)
	return id
}

// AppendLive adds returns that happened after publication. Only the author can
// call it, and the record can only grow: nothing already stored can change.
func AppendLive(cur realm, id, liveReturns string) int {
	s := mustGet(id)
	if cur.Previous().Address() != s.Author {
		panic("only the author can append live returns")
	}
	rets, err := metrics.ParseReturns(liveReturns, MaxAppendPerCall)
	if err != nil {
		panic(err.Error())
	}
	if len(s.Live)+len(rets) > MaxLivePeriods {
		panic("live record is full")
	}
	h := runtime.ChainHeight()
	for _, r := range rets {
		s.Live = append(s.Live, r)
		s.LiveHeights = append(s.LiveHeights, h)
	}
	chain.Emit("LiveAppended", "id", id, "periods", strconv.Itoa(len(rets)))
	return len(s.Live)
}

// Endorse marks a strategy as worth following. One endorsement per address;
// authors cannot endorse their own strategies.
func Endorse(cur realm, id string) int {
	s := mustGet(id)
	who := cur.Previous().Address()
	if who == s.Author {
		panic("you cannot endorse your own strategy")
	}
	if s.Endorsers.Has(who.String()) {
		panic("already endorsed")
	}
	if s.Endorsers.Size() >= MaxEndorsements {
		panic("endorsement limit reached")
	}
	s.Endorsers.Set(who.String(), runtime.ChainHeight())
	chain.Emit("StrategyEndorsed", "id", id, "by", who.String())
	return s.Endorsers.Size()
}

// Stats is a read-only summary of one strategy, for other realms and tools.
type Stats struct {
	BacktestPeriods int
	LivePeriods     int
	BacktestReturn  int64 // bp
	LiveReturn      int64 // bp
	BacktestSharpe  int64 // x100
	LiveSharpe      int64 // x100
	BacktestMaxDD   int64 // bp
	LiveMaxDD       int64 // bp
	Endorsements    int
}

// GetStats returns the computed metrics of a strategy.
func GetStats(id string) Stats {
	s := mustGet(id)
	return s.stats()
}

// Count returns the number of published strategies.
func Count() int {
	return strategies.Size()
}

func (s *Strategy) stats() Stats {
	return Stats{
		BacktestPeriods: len(s.Backtest),
		LivePeriods:     len(s.Live),
		BacktestReturn:  metrics.TotalReturnBP(s.Backtest),
		LiveReturn:      metrics.TotalReturnBP(s.Live),
		BacktestSharpe:  metrics.SharpeX100(s.Backtest, s.PeriodsPerYear),
		LiveSharpe:      metrics.SharpeX100(s.Live, s.PeriodsPerYear),
		BacktestMaxDD:   metrics.MaxDrawdownBP(s.Backtest),
		LiveMaxDD:       metrics.MaxDrawdownBP(s.Live),
		Endorsements:    s.Endorsers.Size(),
	}
}

func mustGet(id string) *Strategy {
	if !strategies.Has(id) {
		panic("strategy not found: " + id)
	}
	return strategies.Get(id).(*Strategy)
}
