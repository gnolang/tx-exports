// Package hook defines Gno-native typed cross-realm hook interfaces for Kestrel CLOB markets.
//
// Unlike EVM/CosmWasm DEXs that serialize opaque byte payloads across contract boundaries,
// Kestrel leverages GnoVM's typed Go interfaces so any external Realm can register itself as
// a dynamic fee controller, volatility circuit-breaker, or compliance/access guard.
package hook

const (
	// SideBid indicates a buy order.
	SideBid uint8 = 0
	// SideAsk indicates a sell order.
	SideAsk uint8 = 1

	// Time-in-force modes.
	TIFGTC      uint8 = 0 // Good-Til-Cancelled
	TIFIOC      uint8 = 1 // Immediate-Or-Cancel
	TIFFOK      uint8 = 2 // Fill-Or-Kill
	TIFPostOnly uint8 = 3 // Maker-Only (reject if crosses spread)

	// NoFeeOverride signals the DEX to keep the market's default fee bps.
	NoFeeOverride int64 = -99999
)

// HookContext is passed to MarketHook.BeforeOrder before an order enters the matching engine.
type HookContext struct {
	MarketID    string
	Trader      address
	Side        uint8
	Price       int64
	Qty         int64
	TIF         uint8
	BestBid     int64
	BestAsk     int64
	LastPrice   int64
	BlockHeight int64
}

// HookDecision is returned by MarketHook.BeforeOrder to allow/reject an order
// and optionally override dynamic maker/taker fees (in bps).
type HookDecision struct {
	Allow       bool
	Reason      string
	MakerFeeBps int64 // Set to NoFeeOverride to use market default
	TakerFeeBps int64 // Set to NoFeeOverride to use market default
}

// TradeContext is delivered to MarketHook.AfterTrade after every matched fill.
type TradeContext struct {
	MarketID    string
	TradeID     uint64
	Price       int64
	BaseQty     int64
	QuoteQty    int64
	TakerSide   uint8
	Maker       address
	Taker       address
	BlockHeight int64
}

// MarketHook is implemented by external Gno Realms attached to a Kestrel market.
// Both callbacks receive `cur realm` so hooks can safely maintain stateful metrics
// (such as EWMA volatility, dynamic fee tiers, or LP inventory guards).
type MarketHook interface {
	// Name returns a human-readable identifier for gnoweb and UI dashboards.
	Name() string
	// BeforeOrder executes before matching. Returning Allow=false aborts order placement.
	BeforeOrder(cur realm, ctx HookContext) HookDecision
	// AfterTrade executes after each matched fill so the hook can update realized metrics.
	AfterTrade(cur realm, ctx TradeContext)
}

// DefaultAllowDecision returns a standard pass-through HookDecision with no fee overrides.
func DefaultAllowDecision() HookDecision {
	return HookDecision{
		Allow:       true,
		Reason:      "",
		MakerFeeBps: NoFeeOverride,
		TakerFeeBps: NoFeeOverride,
	}
}
