// Package meridian implements an on-chain binary prediction market on Gno.land
// powered by a deterministic complete-set CPMM (/p/.../cpmm) and optimistic
// bond-backed resolution with a challenge window and arbiter fallback.
package meridian

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1wxcmy8ngwf2mxpa2sd3le6qhfzvt0eqv3e966n/cpmm"
	"gno.land/p/nt/avl/v0"
)

const (
	DenomUgnot = "ugnot"

	// Economic bounds (1 GNOT = 1_000_000 ugnot)
	MinSeedUgnot          int64 = 1_000_000 // 1 GNOT minimum initial liquidity
	MinTradeUgnot         int64 = 10_000    // 0.01 GNOT minimum trade
	DefaultFeeBps         int64 = 100       // 1.00% LP trading fee
	DefaultResolutionBond int64 = 1_000_000 // 1 GNOT optimistic proposal/dispute bond

	// Timing bounds
	MinChallengeWindowSec int64 = 300    // 5 minutes (enables live testnet demoing)
	MaxChallengeWindowSec int64 = 604800 // 7 days

	// Storage-deposit safety bounds (100 ugnot/byte on Gno.land)
	MaxQuestionLen   = 180
	MaxCriteriaLen   = 500
	MaxEvidenceLen   = 240
	MaxHistoryPoints = 64

	// Market lifecycle status constants
	StatusOpen        = "OPEN"
	StatusProposed    = "PROPOSED"
	StatusDisputed    = "DISPUTED"
	StatusResolvedYes = "RESOLVED_YES"
	StatusResolvedNo  = "RESOLVED_NO"
)

// PricePoint records a single point in a market's bounded probability history.
type PricePoint struct {
	Timestamp   int64
	BlockHeight int64
	YesProbBps  int64
	VolumeUgnot int64
}

// Market holds all on-chain state for one binary prediction market.
type Market struct {
	ID                 uint64
	Creator            address
	Question           string
	Category           string
	Criteria           string
	CreatedAt          int64
	CloseTime          int64
	ChallengeWindowSec int64

	Pool               *cpmm.Pool
	CollateralUgnot    int64
	FeesAccrued        int64
	VolumeUgnot        int64
	TradeCount         uint64
	LiquidityWithdrawn bool

	History []PricePoint

	Status               string
	ResolutionBond       int64
	Proposer             address
	ProposedYes          bool
	ProposedAt           int64
	EvidenceURL          string
	Challenger           address
	ChallengeEvidenceURL string
}

// Position holds one user's YES and NO shares in a single market.
type Position struct {
	YesShares int64
	NoShares  int64
	Claimed   bool
}

// --- Read-only DTOs returned by value for vm/qeval_json ---

// ProtocolStats summarizes global Meridian protocol telemetry.
type ProtocolStats struct {
	MarketCount          uint64
	OpenMarketCount      uint64
	TotalVolumeUgnot     int64
	TotalCollateralUgnot int64
	TotalTrades          uint64
	Arbiter              string
	FeeBps               int64
	ResolutionBondUgnot  int64
}

// MarketView is a compact summary of a market for directory listings.
type MarketView struct {
	ID                 uint64
	Creator            string
	Question           string
	Category           string
	Status             string
	YesProbBps         int64
	YesReserve         int64
	NoReserve          int64
	CollateralUgnot    int64
	VolumeUgnot        int64
	TradeCount         uint64
	CreatedAt          int64
	CloseTime          int64
	ChallengeWindowSec int64
	ProposedYes        bool
	ProposedAt         int64
	SparklineBps       []int64
}

// MarketDetailView includes full criteria, resolution metadata, and price history.
type MarketDetailView struct {
	ID                   uint64
	Creator              string
	Question             string
	Category             string
	Criteria             string
	Status               string
	YesProbBps           int64
	YesReserve           int64
	NoReserve            int64
	FeeBps               int64
	CollateralUgnot      int64
	FeesAccrued          int64
	VolumeUgnot          int64
	TradeCount           uint64
	LiquidityWithdrawn   bool
	CreatedAt            int64
	CloseTime            int64
	ChallengeWindowSec   int64
	ResolutionBond       int64
	Proposer             string
	ProposedYes          bool
	ProposedAt           int64
	EvidenceURL          string
	Challenger           string
	ChallengeEvidenceURL string
	History              []PricePoint
}

// PositionView reports one user's holdings in a market.
type PositionView struct {
	MarketID  uint64
	Address   string
	YesShares int64
	NoShares  int64
	Claimed   bool
}

// PortfolioEntry combines a user's position with its market summary.
type PortfolioEntry struct {
	MarketID        uint64
	Question        string
	Category        string
	Status          string
	YesProbBps      int64
	YesShares       int64
	NoShares        int64
	Claimed         bool
	ClaimableUgnot  int64
	IsCreator       bool
	CanWithdrawLP   bool
	EstLPValueUgnot int64
}

// QuoteView returns an exact buy or sell trade preview.
type QuoteView struct {
	OutputAmount  int64
	FeeUgnot      int64
	NewYesProbBps int64
	OldYesProbBps int64
}

// --- Persistent Realm State (unexported globals) ---

var (
	arbiter              address
	nextMarketID         uint64 = 1
	markets              avl.Tree // key: marketKey(id) -> *Market
	positions            avl.Tree // key: posKey(id, addr) -> *Position
	userMarkets          avl.Tree // key: userMarketKey(addr, id) -> uint64
	totalVolumeUgnot     int64
	totalCollateralUgnot int64
	totalTrades          uint64
)

func init() {
	arbiter = unsafe.OriginCaller()
}

// --- Internal state & formatting helpers ---

func marketKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 10 {
		return s
	}
	return strings.Repeat("0", 10-len(s)) + s
}

func posKey(marketID uint64, addr address) string {
	return marketKey(marketID) + ":" + addr.String()
}

func userMarketPrefix(addr address) string {
	return addr.String() + ":"
}

func userMarketKey(addr address, marketID uint64) string {
	return addr.String() + ":" + marketKey(marketID)
}

func getMarket(id uint64) *Market {
	v := markets.Get(marketKey(id))
	if v == nil {
		return nil
	}
	return v.(*Market)
}

func mustGetMarket(id uint64) *Market {
	m := getMarket(id)
	if m == nil {
		panic("meridian: market not found")
	}
	return m
}

func getPosition(marketID uint64, addr address) *Position {
	v := positions.Get(posKey(marketID, addr))
	if v == nil {
		return nil
	}
	return v.(*Position)
}

func getOrCreatePosition(marketID uint64, addr address) *Position {
	p := getPosition(marketID, addr)
	if p != nil {
		return p
	}
	p = &Position{}
	positions.Set(posKey(marketID, addr), p)
	userMarkets.Set(userMarketKey(addr, marketID), marketID)
	return p
}

func recordPricePoint(m *Market, ts, height, probBps, vol int64) {
	pt := PricePoint{
		Timestamp:   ts,
		BlockHeight: height,
		YesProbBps:  probBps,
		VolumeUgnot: vol,
	}
	if len(m.History) < MaxHistoryPoints {
		m.History = append(m.History, pt)
		return
	}
	// Bounded ring shift keeps storage deposit O(1) per market.
	copy(m.History[0:], m.History[1:])
	m.History[MaxHistoryPoints-1] = pt
}

func isValidCategory(cat string) bool {
	switch cat {
	case "Gno", "Crypto", "Tech", "Macro", "Other":
		return true
	default:
		return false
	}
}

func isResolved(status string) bool {
	return status == StatusResolvedYes || status == StatusResolvedNo
}

func winningSharesInPool(m *Market) int64 {
	if m.Status == StatusResolvedYes {
		return m.Pool.YesReserve
	}
	if m.Status == StatusResolvedNo {
		return m.Pool.NoReserve
	}
	return 0
}

// requireUgnotSend returns the attached ugnot amount and rejects mixed/foreign
// coin denominations so callers can never accidentally trap non-ugnot tokens.
func requireUgnotSend() int64 {
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != DenomUgnot {
		panic("meridian: send ugnot only")
	}
	return coins[0].Amount
}
