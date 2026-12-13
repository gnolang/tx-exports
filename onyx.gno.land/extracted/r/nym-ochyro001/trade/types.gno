package trade

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-ochyro001/policy"
)

const (
	// Canonical live GnoSwap token paths on Gno.land Onyx (onyx-1).
	TokenWUGNOT    = "gno.land/r/gnoland/wugnot.wugnot"
	TokenGNS       = "gno.land/r/gnoswap/gns.GNS"
	DefaultFeeTier = "3000"

	SymbolGNOT = "GNOT"
	SymbolGNS  = "GNS"

	maxAuditLogsPerVault = 60
	maxInt64             = int64(^uint64(0) >> 1)
)

// TradeVault holds wrapped GNOT (wugnot) and GNS owned strictly by a single
// master wallet address. Registered Bot Keys can execute GnoSwap trades within
// strict daily caps and slippage bounds, and can NEVER withdraw funds.
type TradeVault struct {
	ID              string
	Owner           address
	Label           string
	WugnotBalance   int64 // 6 decimals (1,000,000 = 1.00 GNOT)
	GnsBalance      int64 // 6 decimals (1,000,000 = 1.00 GNS)
	Frozen          bool
	CreatedAtHeight int64
	BotKeys         *avl.Tree // string(botAddr) -> *BotKeyGrant
	Logs            []TradeEvent
	TotalVolume     int64 // Cumulative swap volume in base units
	SwapCount       int64
	BlockedCount    int64
}

// BotKeyGrant binds a disposable bot address to Trade-Only GnoSwap permissions.
// Withdrawals are architecturally forbidden for every BotKeyGrant.
type BotKeyGrant struct {
	BotAddr         address
	Label           string
	Policy          policy.Policy
	Window          policy.WindowState
	MaxSlippageBps  int64 // Basis points (e.g. 200 = 2.00% max slippage below live quote)
	AllowedPairs    []string
	CreatedAtHeight int64
}

// TradeEvent is an immutable on-chain audit record rendered on gnoweb and
// exposed via JSON for zero-backend monitoring.
type TradeEvent struct {
	ID        string
	Height    int64
	Action    string // CREATED, DEPOSIT, WITHDRAW, BOT_KEY_GRANTED, BOT_SWAP, BLOCKED, BOT_KEY_REVOKED, FROZEN, UNFROZEN
	Actor     address
	TokenIn   string
	TokenOut  string
	AmountIn  int64
	AmountOut int64
	Code      string
	Memo      string
}
