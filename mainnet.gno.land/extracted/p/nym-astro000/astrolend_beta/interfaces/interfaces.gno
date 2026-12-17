// Package interfaces defines the Gno 0.9 cross-realm interfaces decoupling
// AstroLend's immutable core from pluggable IRMs, Oracles, AssetAdapters,
// FlashLoanReceivers, and Curated Vaults.
package interfaces

import "gno.land/p/nym-astro000/astrolend_beta/types"

// AssetAdapter provides custom custody & valuation hooks (e.g. AstroPerp sALP/ALP, AstroLock NFT).
// State-mutating methods MUST take `cur realm` and assert `cur.Previous().Address() == coreAddr`.
type AssetAdapter interface {
	AssetID() string
	Decimals() uint8
	TransferIn(cur realm, from address, amount uint64, auxData string) error
	TransferOut(cur realm, to address, amount uint64, auxData string) error
	BalanceOf(owner address) uint64
	ValidateTransferable(owner address, amount uint64) error
}

// IRM computes per-second borrow rate (WAD = 1e18) and updates market rate state.
type IRM interface {
	BorrowRate(cur realm, m types.MarketParams, s types.MarketState) uint64
	BorrowRateView(m types.MarketParams, s types.MarketState, nowUnix int64) uint64
}

// PriceOracle resolves collateral & loan USD8 prices and enforces PoR bridge health.
type PriceOracle interface {
	GetPriceUSD8(cur realm, collFeedID, loanFeedID, packedObs string) (collUSD8 uint64, loanUSD8 uint64, ok bool)
	GetPriceReadOnly(collFeedID, loanFeedID string) (collUSD8 uint64, loanUSD8 uint64, stale bool)
	AssertBridgeHealthy(reserveID string)
	IsSafeMode(feedID string) bool
}

// FlashLoanReceiver receives flash-borrowed assets and MUST return amount+fee to Core before returning.
type FlashLoanReceiver interface {
	ReceiverAddress() address
	OnAstroFlashLoan(cur realm, initiator address, assetKey string, amount uint64, fee uint64, data string) error
}

// LendingCore is the minimal interface used by Curated Vaults (vault_v1), enabling
// seamless zero-migration reallocations across core_v1 -> core_v2 upgrades.
type LendingCore interface {
	Address() address
	GetMarket(id types.MarketID) (types.MarketParams, types.MarketState, bool)
	GetPosition(id types.MarketID, user address) types.Position
	ExpectedSupplyAssets(id types.MarketID, user address, nowUnix int64) uint64
	AccrueInterest(cur realm, marketID string)
	Supply(cur realm, marketID string, assets uint64, minShares uint64, onBehalf address) (uint64, uint64)
	Withdraw(cur realm, marketID string, assets uint64, shares uint64, onBehalf address, receiver address) (uint64, uint64)
}

// OracleSafeModeChecker is an optional extension implemented by core_v1 so vaults can
// verify SafeMode across any registered PriceOracle module (not only "astro_oracle_v2").
type OracleSafeModeChecker interface {
	IsOracleSafeMode(oracleID, feedID string) bool
}
