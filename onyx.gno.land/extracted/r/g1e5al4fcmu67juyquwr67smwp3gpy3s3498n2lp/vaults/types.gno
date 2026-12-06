package vaults

import (
	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/venue"
)

const (
	// Vault lifecycle statuses.
	StatusActive          = "ACTIVE"
	StatusPaused          = "PAUSED"
	StatusStoppedDrawdown = "STOPPED_DRAWDOWN"

	// Canonical onyx-1 GRC20 token registry keys.
	DefaultBaseTokenKey  = "gno.land/r/gnoland/wugnot.wugnot"
	DefaultQuoteTokenKey = "gno.land/r/gnoswap/gns.GNS"

	maxVaultNameLen = 64
	maxHistoryPts   = 64
)

// FollowerShare tracks an individual follower's (or leader's) vault shares and
// High-Water-Mark cost basis.
type FollowerShare struct {
	Address        address
	Shares         int64
	HWMNAVPerShare int64
	TotalDeposited int64
	TotalWithdrawn int64
}

// TradeRecord captures an atomic executed swap on the vault's execution venue.
type TradeRecord struct {
	ID          uint64
	Timestamp   int64
	BlockHeight int64
	Operator    address
	TokenIn     string
	TokenOut    string
	AmountIn    int64
	QuotedOut   int64
	AmountOut   int64
	MinOut      int64
	NAVBefore   int64
	NAVAfter    int64
}

// NAVPoint stores a historical valuation checkpoint for equity-curve rendering.
type NAVPoint struct {
	Timestamp   int64
	BlockHeight int64
	NAVPerShare int64
	TotalNAV    int64
}

// Vault holds isolated state, guardrails, and sub-realm treasury coordinates
// for a single non-custodial copy-trading vault.
type Vault struct {
	ID                 uint64
	Name               string
	Subpath            string
	Treasury           address
	Leader             address
	Operator           venue.OperatorSpec
	Risk               venue.RiskConfig
	BaseToken          string
	QuoteToken         string
	Status             string
	TotalShares        int64
	InitialNAVPerShare int64
	PeakNAVPerShare    int64
	LastNAVPerShare    int64
	TotalPerfFeesPaid  int64
	TotalTrades        uint64
	CreatedAt          int64
	CreatedHeight      int64
	Followers          *avl.Tree // address string -> *FollowerShare
	Trades             []*TradeRecord
	NAVHistory         []*NAVPoint
}
