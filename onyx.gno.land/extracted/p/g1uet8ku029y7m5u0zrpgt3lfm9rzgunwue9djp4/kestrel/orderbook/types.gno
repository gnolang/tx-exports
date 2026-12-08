// Package orderbook implements a deterministic, O(log N) Central Limit Order Book (CLOB)
// matching engine built on Gno's native AVL trees with strict price-time priority,
// self-trade prevention, Post-Only / IOC / FOK support, TWAP oracle accumulation,
// and on-chain SVG depth chart rendering.
package orderbook

import "errors"

const (
	SideBid uint8 = 0
	SideAsk uint8 = 1

	TIFGTC      uint8 = 0 // Good-Til-Cancelled
	TIFIOC      uint8 = 1 // Immediate-Or-Cancel
	TIFFOK      uint8 = 2 // Fill-Or-Kill
	TIFPostOnly uint8 = 3 // Maker-Only

	// MaxRecentTrades bounds the on-chain trade ring buffer to prevent unbounded state growth.
	MaxRecentTrades = 128
)

var (
	ErrInvalidSide             = errors.New("orderbook: invalid side")
	ErrInvalidTIF              = errors.New("orderbook: invalid time-in-force")
	ErrInvalidPrice            = errors.New("orderbook: price must be positive and aligned to tick")
	ErrInvalidQty              = errors.New("orderbook: quantity below minimum lot size")
	ErrPostOnlyWouldCross      = errors.New("orderbook: post-only order would cross spread")
	ErrFOKInsufficientLiquidity = errors.New("orderbook: FOK order cannot be fully filled")
	ErrOrderNotFound           = errors.New("orderbook: order not found")
	ErrUnauthorized            = errors.New("orderbook: caller is not order owner")
	ErrEmptyBook               = errors.New("orderbook: no opposing liquidity for market order")
)

// Order represents a resting limit order inside the orderbook.
type Order struct {
	ID            uint64
	Trader        address
	Side          uint8
	Price         int64
	OrigQty       int64
	Remaining     int64
	LockedQuote   int64 // Remaining quote escrow locked for BID orders (0 for ASK)
	CreatedHeight int64
}

// Fill records a single maker-taker execution generated during matching.
type Fill struct {
	TradeID         uint64
	MakerOrderID    uint64
	TakerOrderID    uint64
	Maker           address
	Taker           address
	TakerSide       uint8
	Price           int64
	BaseQty         int64
	QuoteQty        int64
	MakerLockedUsed int64 // Exact quote escrow consumed from maker's bid order
	BlockHeight     int64
}

// Level represents aggregated liquidity at a single price point.
type Level struct {
	Price      int64
	TotalQty   int64
	OrderCount int
}

// PlaceResult captures the full deterministic outcome of an order placement
// so the calling DEX realm can settle exact vault balances with zero dust.
type PlaceResult struct {
	OrderID            uint64
	Fills              []Fill
	SelfTradeCancelled []*Order
	FilledBase         int64
	FilledQuote        int64
	RemainingBase      int64
	Resting            bool
	RestingOrder       *Order
}

// BookStats summarizes real-time market state and TWAP oracle telemetry.
type BookStats struct {
	BestBid     int64
	BestAsk     int64
	MidPrice    int64
	SpreadBps   int64
	LastPrice   int64
	TWAP        int64
	VolumeBase  int64
	VolumeQuote int64
	TradeCount  uint64
	OpenOrders  int
}
