// Package types defines canonical structs, IDs, constants, and sentinel errors
// shared across AstroLend's immutable core, pluggable adapters, and curated vaults.
package types

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
)

type AssetKind uint8

const (
	AssetNativeUgnot   AssetKind = 0
	AssetGRC20         AssetKind = 1
	AssetCustomAdapter AssetKind = 2
)

const (
	MaxFeeBps          uint64 = 2_500 // 25.00% max protocol reserve cut
	MaxLLTVBps         uint64 = 9_500 // 95.00% max liquidation LTV
	MaxVaultMarkets    int    = 5     // hard bound preventing GnoVM OOG loops
	DefaultTimelockSec int64  = 86_400
	MinTimelockSec     int64  = 3_600
	MaxTimelockSec     int64  = 14 * 86_400
	MaxVaultMgmtBps    uint64 = 300   // 3.00%/yr cap
	MaxVaultPerfBps    uint64 = 3_000 // 30.00% performance fee cap
	MaxPlatformSplit   uint64 = 5_000 // 50.00% platform cut of curator fee
)

var (
	ErrUnauthorized        = errors.New("astrolend: unauthorized caller")
	ErrInvalidConfig       = errors.New("astrolend: invalid configuration")
	ErrInvalidAmount       = errors.New("astrolend: invalid amount")
	ErrPaused              = errors.New("astrolend: action paused")
	ErrMarketExists        = errors.New("astrolend: market already exists")
	ErrMarketNotFound      = errors.New("astrolend: market not found")
	ErrUnlistedModule      = errors.New("astrolend: module or lltv not whitelisted")
	ErrSupplyCapExceeded   = errors.New("astrolend: supply cap exceeded")
	ErrBorrowCapExceeded   = errors.New("astrolend: borrow cap exceeded")
	ErrInsufficientLiq     = errors.New("astrolend: insufficient market liquidity")
	ErrInsufficientHealth  = errors.New("astrolend: insufficient collateral / health factor < 1")
	ErrPositionHealthy     = errors.New("astrolend: borrower position is healthy")
	ErrStalePrice          = errors.New("astrolend: stale or invalid oracle price")
	ErrOracleSafeMode      = errors.New("astrolend: oracle safe mode active")
	ErrBridgeUnhealthy     = errors.New("astrolend: por_v2 bridge circuit breaker active")
	ErrZeroShares          = errors.New("astrolend: converted shares is zero")
	ErrZeroAssets          = errors.New("astrolend: converted assets is zero")
	ErrSlippageExceeded    = errors.New("astrolend: slippage tolerance exceeded")
	ErrReentrancy          = errors.New("astrolend: reentrancy detected")
	ErrTimelockNotElapsed  = errors.New("astrolend: timelock not elapsed")
	ErrNoPendingChange     = errors.New("astrolend: no pending change")
	ErrMaxMarketsExceeded  = errors.New("astrolend: vault market limit (5) exceeded")
	ErrDuplicateMarket     = errors.New("astrolend: duplicate market in queue")
	ErrInvalidFlashLoan    = errors.New("astrolend: flash loan invariant violated")
	ErrInvariantBroken     = errors.New("astrolend: core invariant violated")
	ErrTransferCooldown    = errors.New("astrolend: collateral asset transfer cooldown active")
)

type MarketID string

// MarketParams immutably defines a single isolated lending market.
type MarketParams struct {
	ID               MarketID
	LoanKind         AssetKind
	LoanAssetID      string // e.g. "ausd" or "ugnot" or grc20reg key
	LoanTokenKey     string // grc20reg key if AssetGRC20, else adapterID
	LoanDecimals     uint8
	CollKind         AssetKind
	CollAssetID      string // e.g. "ugnot", "weth", "ausd", "salp", "alp"
	CollTokenKey     string // grc20reg key if AssetGRC20, else adapterID
	CollDecimals     uint8
	OracleID         string // registered Oracle module ID
	CollFeedID       string // e.g. "GNOT/USD", "ETH/USD"
	LoanFeedID       string // e.g. "AUSD/USD", "GNOT/USD"
	CollPoRReserveID string // e.g. "WETH_BRIDGE" or ""
	LoanPoRReserveID string // e.g. "IBCUSDC_BRIDGE" or ""
	IRMID            string // registered IRM module ID
	LLTVBps          uint64 // Liquidation LTV in basis points (e.g. 7500 = 75%)
}

// ComputeMarketID deterministically computes the canonical SHA256 hex MarketID.
func ComputeMarketID(p MarketParams) MarketID {
	raw := strings.Join([]string{
		"ASTROLEND_MKT_V1",
		strconv.Itoa(int(p.LoanKind)),
		p.LoanAssetID,
		p.LoanTokenKey,
		strconv.Itoa(int(p.CollKind)),
		p.CollAssetID,
		p.CollTokenKey,
		p.OracleID,
		p.CollFeedID,
		p.LoanFeedID,
		p.CollPoRReserveID,
		p.LoanPoRReserveID,
		p.IRMID,
		strconv.FormatUint(p.LLTVBps, 10),
	}, "|")
	sum := sha256.Sum256([]byte(raw))
	return MarketID(hex.EncodeToString(sum[:16])) // 128-bit unique market slug (32 hex chars)
}

// MarketState stores live isolated accounting & risk caps for a single market.
type MarketState struct {
	TotalSupplyAssets  uint64
	TotalSupplyShares  uint64
	TotalBorrowAssets  uint64
	TotalBorrowShares  uint64
	InsuranceReserve   uint64 // market-local bad debt cushion (LoanDecimals)
	ProtocolFeeAssets  uint64 // cumulative protocol fees converted/tracked (LoanDecimals)
	SupplyCapAssets    uint64
	BorrowCapAssets    uint64
	FeeBps               uint64 // Reserve cut on borrow interest (e.g. 1000 = 10%)
	LastUpdate           int64
	InterestRemainderWad uint64 // sub-unit WAD remainder carried across 0-interest accruals
	BorrowPaused         bool
	SupplyPaused       bool
	LiquidationPaused  bool
	CreatedAt          int64
}

// Position stores a single user's isolated state in one market.
type Position struct {
	SupplyShares uint64
	BorrowShares uint64
	Collateral   uint64
}

func (p Position) IsZero() bool {
	return p.SupplyShares == 0 && p.BorrowShares == 0 && p.Collateral == 0
}

// VaultMarketConfig tracks a Curated Vault's allocation cap for one Core market.
type VaultMarketConfig struct {
	CoreID      string
	MarketID    MarketID
	CapAssets   uint64
	Enabled     bool
	RemovableAt int64
}

type PendingUint64 struct {
	Value   uint64
	ValidAt int64
	Pending bool
}

type PendingCap struct {
	CoreID   string
	MarketID MarketID
	Cap      uint64
	ValidAt  int64
}
