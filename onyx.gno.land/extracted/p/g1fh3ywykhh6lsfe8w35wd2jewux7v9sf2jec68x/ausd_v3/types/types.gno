// Package types defines the canonical aUSD data structures, protocol constants,
// bounded-governance validation and sentinel errors shared by every r/ausd realm.
package types

import (
	"errors"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/fp"
)

// ---------------------------------------------------------------- branch kinds

type BranchKind string

const (
	BranchNativeUgnot  BranchKind = "NATIVE_UGNOT"
	BranchBridgedGRC20 BranchKind = "BRIDGED_GRC20"
	BranchLPNFTFuture  BranchKind = "LP_NFT_FUTURE" // Reserved for Phase 2 GnoSwap CLMM
)

// IsValid reports whether k is a known branch kind.
func (k BranchKind) IsValid() bool {
	return k == BranchNativeUgnot || k == BranchBridgedGRC20 || k == BranchLPNFTFuture
}

// ---------------------------------------------------------------- bounded governance limits

const (
	// MinMCRBps: governance may never set MCR below 110%.
	MinMCRBps uint64 = 11_000
	// MaxRateCooldownSec: governance may never set a rate cooldown above 14 days.
	MaxRateCooldownSec int64 = 14 * 86_400
	// DefaultRateCooldownSec is the 7-day rate-change cooldown.
	DefaultRateCooldownSec int64 = 7 * 86_400
	// DefaultSPWithdrawCooldownSec is the anti-JIT Stability Pool withdrawal cooldown (1 hour).
	DefaultSPWithdrawCooldownSec int64 = 3_600
	// MaxSPWithdrawCooldownSec caps Stability Pool withdrawal cooldown at 24 hours.
	MaxSPWithdrawCooldownSec int64 = 86_400
	// DefaultPSMSupplyRefWindowSec is the PSM dynamic supply reference ramp window (24 hours).
	DefaultPSMSupplyRefWindowSec int64 = 86_400
	// MaxPSMSupplyRefWindowSec caps the PSM supply reference ramp window at 7 days.
	MaxPSMSupplyRefWindowSec int64 = 7 * 86_400
	// DefaultRedeemHalfLifeSec is the 6h base-rate half-life (limits post-redemption fee overhang).
	DefaultRedeemHalfLifeSec int64 = 6 * 3_600
	// DefaultMinRedeemAusd enforces a 10 aUSD minimum redemption floor (unless clearing full branch debt).
	DefaultMinRedeemAusd uint64 = 10_000_000
	// MintVelocityWindowSec is the 1-hour rolling leaky-bucket window for hourly mint velocity caps.
	MintVelocityWindowSec int64 = 3_600
	// MaxPSMSupplyBps: PSM may never exceed 50% of aUSD supply.
	MaxPSMSupplyBps uint64 = 5_000
	// MaxPSMFeeBps caps PSM swap fees at 5%.
	MaxPSMFeeBps uint64 = 500
	// MaxCollateralDecimals bounds CollateralDecimals / TokenDecimals (keeps 10^dec * value inside U128).
	MaxCollateralDecimals uint8 = 24
	// MaxLiqBonusBps caps SP bonus + keeper tip at 20%.
	MaxLiqBonusBps uint64 = 2_000
	// AusdDecimals is the aUSD token precision.
	AusdDecimals uint8 = 6
	// PriceDecimals is the mandatory oracle precision (GNO-L6).
	PriceDecimals uint8 = 8
	// FeeShareSPBps / FeeShareReserveBps / FeeShareEcosystemBps split interest & rate-change fees.
	FeeShareSPBps        uint64 = 7_500
	FeeShareReserveBps   uint64 = 1_500
	FeeShareEcosystemBps uint64 = 1_000
)

// ---------------------------------------------------------------- sentinel errors

var (
	ErrOverflow             = errors.New("ausd: arithmetic overflow")
	ErrUnderflow            = errors.New("ausd: arithmetic underflow")
	ErrDivisionByZero       = errors.New("ausd: division by zero")
	ErrInvalidAmount        = errors.New("ausd: invalid amount")
	ErrInvalidConfig        = errors.New("ausd: invalid configuration")
	ErrInvalidU128          = errors.New("ausd: invalid U128 string")
	ErrUnauthorized         = errors.New("ausd: unauthorized caller")
	ErrNotDelegate          = errors.New("ausd: caller is not the vault rate delegate")
	ErrPaused               = errors.New("ausd: protocol paused")
	ErrMintPaused           = errors.New("ausd: minting paused")
	ErrBranchNotFound       = errors.New("ausd: branch not found")
	ErrBranchExists         = errors.New("ausd: branch already registered")
	ErrBranchShutdown       = errors.New("ausd: branch is shut down")
	ErrVaultNotFound        = errors.New("ausd: vault not found")
	ErrBelowMCR             = errors.New("ausd: collateral ratio below MCR")
	ErrBelowCCR             = errors.New("ausd: collateral ratio below CCR in recovery mode")
	ErrBelowMinDebt         = errors.New("ausd: debt below branch minimum")
	ErrDebtCapExceeded      = errors.New("ausd: branch debt cap exceeded")
	ErrGlobalCapExceeded    = errors.New("ausd: global debt cap exceeded")
	ErrRateOutOfBounds      = errors.New("ausd: annual rate outside branch bounds")
	ErrMaxFeeExceeded       = errors.New("ausd: fee exceeds caller maximum")
	ErrSlippage             = errors.New("ausd: output below caller minimum")
	ErrInvalidDecimals      = errors.New("ausd: oracle price decimals must be 8")
	ErrInvalidPrice         = errors.New("ausd: invalid oracle price")
	ErrStalePrice           = errors.New("ausd: stale oracle price")
	ErrOracleSafeMode       = errors.New("ausd: oracle safe mode, debt expansion disabled")
	ErrBridgeUnhealthy      = errors.New("ausd: bridge proof-of-reserve unhealthy")
	ErrStablecoinDepegged   = errors.New("ausd: PSM collateral depegged below guard")
	ErrPSMAssetNotFound     = errors.New("ausd: PSM asset not configured")
	ErrPSMPaused            = errors.New("ausd: PSM direction paused")
	ErrPSMCapExceeded       = errors.New("ausd: PSM mint cap exceeded")
	ErrInsufficientBalance  = errors.New("ausd: insufficient balance")
	ErrInsufficientDeposit  = errors.New("ausd: insufficient stability pool deposit")
	ErrBelowMinDeposit      = errors.New("ausd: stability pool deposit below minimum")
	ErrEmptyPool            = errors.New("ausd: stability pool is empty")
	ErrOffsetExceedsPool    = errors.New("ausd: debt offset exceeds stability pool deposits")
	ErrNothingToLiquidate   = errors.New("ausd: no liquidatable vault")
	ErrNothingToRedeem      = errors.New("ausd: no redeemable vault")
	ErrInvariantViolation   = errors.New("ausd: invariant violation")
	ErrOriginSendNotAllowed = errors.New("ausd: OriginSend only accepted from direct user calls")
	ErrInvalidAddress       = errors.New("ausd: invalid address")
	ErrNoPendingAdmin       = errors.New("ausd: no pending admin")
	ErrFaucetDisabled       = errors.New("ausd: faucet disabled")
	ErrFaucetCooldown       = errors.New("ausd: faucet cooldown active")
	ErrEngineAlreadySet     = errors.New("ausd: engine address already set")
	ErrEngineNotSet         = errors.New("ausd: engine address not set")
	ErrPoolExists           = errors.New("ausd: stability pool already registered")
	ErrPoolNotFound         = errors.New("ausd: stability pool not found")
	ErrFundsNotReceived     = errors.New("ausd: expected funds were not received")
	ErrNoDeposit            = errors.New("ausd: no stability pool deposit")
	ErrWithdrawCooldown     = errors.New("ausd: stability pool withdrawal cooldown active")
	ErrMintVelocityExceeded = errors.New("ausd: hourly mint velocity cap exceeded")
)

// ---------------------------------------------------------------- canonical structs (TECHNICAL_SPEC §2.2)

type BranchConfig struct {
	BranchID              string
	Kind                  BranchKind
	Symbol                string
	TokenRegistryKey      string // empty for ugnot; grc20reg key for GRC-20
	CollateralDecimals    uint8  // 6 (ugnot/aUSDC), 8 (wBTC), 18 (wETH)...
	OracleFeedID          string // "GNOT/USD", "ETH/USD", "ATOM/USD"
	PoRReserveID          string // empty for NATIVE_UGNOT; e.g. "WETH_BRIDGE" for BRIDGED_GRC20
	MCRBps                uint64 // e.g. 15000 (150%) ugnot, 12500 (125%) wETH
	CCRBps                uint64 // e.g. 18000 (180%)
	SCRBps                uint64 // shutdown CR, e.g. 11500 (115%)
	MinDebtAusd           uint64 // 100_000_000 (100 aUSD)
	LiqGasReserveAusd     uint64 // 10_000_000 (10 aUSD)
	LiqSPBonusBps         uint64 // e.g. 500 (5.00%)
	LiqKeeperTipBps       uint64 // e.g. 50 (0.50%)
	MinRateBps            uint64 // 50 (0.50%/yr)
	MaxRateBps            uint64 // 5000 (50.00%/yr)
	RateCooldownSec       int64  // 604800 (7 days)
	DebtCapAusd           uint64 // branch debt ceiling
	RedeemBaseHalfLifeSec int64  // 21600 (6h)
	MinRedeemFeeBps       uint64 // 50 (0.50%)
	MaxRedeemFeeBps       uint64 // 500 (5.00%)
	MaxHourlyMintAusd     uint64 // 1h leaky-bucket mint velocity cap (0 = disabled)
	MintPaused            bool
	Shutdown              bool
}

type BranchState struct {
	TotalCollateral            uint64 // CollateralDecimals units
	TotalPrincipalDebt         uint64 // 1e6
	BorrowIndex                string // U128 (1e18 = 1.0)
	LastAccrualTime            int64
	RedistCollPerDebt          string // U128 (L_Coll)
	RedistDebtPerDebt          string // U128 (L_Debt)
	RedeemBaseRateBps          uint64 // current base rate (bps, synced ceil view of RedeemBaseRateE18)
	RedeemBaseRateE18          uint64 // current base rate at 1e18 scale (immune to 1-micro dust bump)
	LastRedeemTime             int64
	ShutdownPriceUsd8          uint64 // frozen price once Shutdown = true
	ShutdownCollPerAusd        string // U128 fixed collateral-per-aUSD ratio after shutdown
	ShutdownRedeemableColl     uint64 // collateral strictly reserved for shutdown par redemptions
	ShutdownAt                 int64  // timestamp when branch entered Shutdown
	ShutdownInitialSurplusPool uint64 // branch collateral remaining above par redemption pool at Shutdown
	ShutdownTotalVaultSurplus  uint64 // sum of positive vault surpluses at Shutdown (for pro-rata payout)
}

type Vault struct {
	ID                 uint64
	BranchID           string
	Owner              address
	Collateral         uint64 // CollateralDecimals units
	PrincipalDebt      uint64 // principal + interest settled at last interaction (1e6)
	LiqGasReserveAusd  uint64 // liquidation gas deposit (1e6)
	AnnualRateBps      uint64 // user-chosen rate (bps)
	LastInterestTime   int64
	LastRateChangeTime int64
	RedistCollSnapshot string // U128 snapshot of L_Coll
	RedistDebtSnapshot string // U128 snapshot of L_Debt
	Delegate           RateDelegateConfig
}

type RateDelegateConfig struct {
	Delegate   address
	MinRateBps uint64
	MaxRateBps uint64
	Enabled    bool
}

type SPDeposit struct {
	Depositor   address
	InitialAusd uint64 // 1e6
	SnapshotP   string // U128 (1e18 scale)
	SnapshotS   string // U128 (coll per unit deposit * 1e18)
	SnapshotB   string // U128 (yield aUSD per unit P * 1e18)
	Epoch           uint64
	Scale           uint64
	UpdatedAt       int64
	LastDepositTime int64
}

type PSMConfig struct {
	AssetID           string // e.g. "ibcUSDC"
	TokenRegKey       string
	TokenDecimals     uint8
	OracleFeedID      string // "USDC/USD"
	PoRReserveID      string // "IBCUSDC_BRIDGE"
	MinFeedUsd8       uint64 // 98_500_000 ($0.985) depeg guard
	FeeInBps          uint64 // 10 (0.10%)
	FeeOutBps         uint64 // 10 (0.10%)
	HardCapAusd       uint64 // absolute cap (e.g. 250_000_000_000 = 250k aUSD)
	MaxSupplyBps      uint64 // dynamic cap as % of aUSD supply (e.g. 2500 = 25%)
	MaxHourlyMintAusd uint64 // 1h leaky-bucket mint velocity cap (0 = disabled)
	PausedIn          bool
	PausedOut         bool
}

// SPPositionView is the read-only depositor position returned by stability_pool.
type SPPositionView struct {
	BranchID          string
	Depositor         address
	InitialAusd       uint64
	CompoundedAusd    uint64
	CollateralGain    uint64
	YieldGainAusd     uint64
	Epoch             uint64
	Scale             uint64
	UpdatedAt         int64
}

// ---------------------------------------------------------------- U128 string helpers

const (
	// ZeroU128 is the canonical string for U128 zero.
	ZeroU128 = "0"
	// OneAccU128 is the canonical string for 1e18 (1.0 in AccScale).
	OneAccU128 = "1000000000000000000"
)

// ValidU128 reports whether s is a canonical-parsable U128 decimal string.
func ValidU128(s string) bool {
	_, ok := fp.ParseU128(s)
	return ok
}

// ---------------------------------------------------------------- constructors & defaults

// NewBranchState returns a fresh branch state at time now (BorrowIndex = 1.0, L = 0).
func NewBranchState(now int64) BranchState {
	return BranchState{
		BorrowIndex:         OneAccU128,
		LastAccrualTime:     now,
		RedistCollPerDebt:   ZeroU128,
		RedistDebtPerDebt:   ZeroU128,
		LastRedeemTime:      now,
		ShutdownCollPerAusd: ZeroU128,
	}
}

// NewSPDeposit returns a deposit snapshot.
func NewSPDeposit(depositor address, initial uint64, p, s, b string, epoch, scale uint64, now int64) SPDeposit {
	return SPDeposit{
		Depositor:   depositor,
		InitialAusd: initial,
		SnapshotP:   p,
		SnapshotS:   s,
		SnapshotB:   b,
		Epoch:           epoch,
		Scale:           scale,
		UpdatedAt:       now,
		LastDepositTime: now,
	}
}

// DefaultUgnotBranchConfig returns the Branch 1 (native ugnot) launch parameters.
func DefaultUgnotBranchConfig() BranchConfig {
	return BranchConfig{
		BranchID:              "ugnot",
		Kind:                  BranchNativeUgnot,
		Symbol:                "GNOT",
		TokenRegistryKey:      "",
		CollateralDecimals:    6,
		OracleFeedID:          "GNOT/USD",
		PoRReserveID:          "",
		MCRBps:                15_000,
		CCRBps:                18_000,
		SCRBps:                11_500,
		MinDebtAusd:           100_000_000,
		LiqGasReserveAusd:     10_000_000,
		LiqSPBonusBps:         500,
		LiqKeeperTipBps:       50,
		MinRateBps:            50,
		MaxRateBps:            5_000,
		RateCooldownSec:       DefaultRateCooldownSec,
		DebtCapAusd:           500_000_000_000,
		RedeemBaseHalfLifeSec: DefaultRedeemHalfLifeSec,
		MinRedeemFeeBps:       50,
		MaxRedeemFeeBps:       500,
	}
}

// DefaultWethBranchConfig returns the Branch 2 (bridged wETH) launch parameters.
func DefaultWethBranchConfig(tokenRegistryKey string, decimals uint8) BranchConfig {
	return BranchConfig{
		BranchID:              "weth",
		Kind:                  BranchBridgedGRC20,
		Symbol:                "wETH",
		TokenRegistryKey:      tokenRegistryKey,
		CollateralDecimals:    decimals,
		OracleFeedID:          "ETH/USD",
		PoRReserveID:          "WETH_BRIDGE",
		MCRBps:                12_500,
		CCRBps:                15_000,
		SCRBps:                11_000,
		MinDebtAusd:           100_000_000,
		LiqGasReserveAusd:     10_000_000,
		LiqSPBonusBps:         450,
		LiqKeeperTipBps:       50,
		MinRateBps:            50,
		MaxRateBps:            5_000,
		RateCooldownSec:       DefaultRateCooldownSec,
		DebtCapAusd:           500_000_000_000,
		RedeemBaseHalfLifeSec: DefaultRedeemHalfLifeSec,
		MinRedeemFeeBps:       50,
		MaxRedeemFeeBps:       500,
		MaxHourlyMintAusd:     50_000_000_000,
	}
}

// DefaultIbcUsdcPSMConfig returns the capped ibcUSDC PSM launch parameters.
func DefaultIbcUsdcPSMConfig(tokenRegKey string) PSMConfig {
	return PSMConfig{
		AssetID:           "ibcUSDC",
		TokenRegKey:       tokenRegKey,
		TokenDecimals:     6,
		OracleFeedID:      "USDC/USD",
		PoRReserveID:      "IBCUSDC_BRIDGE",
		MinFeedUsd8:       98_500_000,
		FeeInBps:          10,
		FeeOutBps:         10,
		HardCapAusd:       250_000_000_000,
		MaxSupplyBps:      2_500,
		MaxHourlyMintAusd: 25_000_000_000,
	}
}

// ---------------------------------------------------------------- validation (bounded governance)

// Validate enforces structural sanity and the bounded-governance invariants
// (MCR >= 110%, SCR < MCR <= CCR, cooldown <= 14 days, sane rate/fee bands).
func (c BranchConfig) Validate() error {
	if c.BranchID == "" || len(c.BranchID) > 32 || c.Symbol == "" || c.OracleFeedID == "" {
		return ErrInvalidConfig
	}
	if !c.Kind.IsValid() {
		return ErrInvalidConfig
	}
	switch c.Kind {
	case BranchNativeUgnot:
		if c.TokenRegistryKey != "" || c.PoRReserveID != "" {
			return ErrInvalidConfig
		}
	case BranchBridgedGRC20:
		if c.TokenRegistryKey == "" || c.PoRReserveID == "" {
			return ErrInvalidConfig
		}
	}
	if c.CollateralDecimals > MaxCollateralDecimals {
		return ErrInvalidConfig
	}
	if c.MCRBps < MinMCRBps || c.SCRBps < fp.BpsScale || c.SCRBps >= c.MCRBps || c.CCRBps < c.MCRBps {
		return ErrInvalidConfig
	}
	if c.MinDebtAusd == 0 || c.DebtCapAusd < c.MinDebtAusd {
		return ErrInvalidConfig
	}
	// check each term on its own first so the sums below can never wrap (GNO-C1)
	if c.LiqSPBonusBps > MaxLiqBonusBps || c.LiqKeeperTipBps > MaxLiqBonusBps {
		return ErrInvalidConfig
	}
	liqExtra, ok := fp.AddU64(c.LiqSPBonusBps, c.LiqKeeperTipBps)
	if !ok || liqExtra > MaxLiqBonusBps {
		return ErrInvalidConfig
	}
	// liquidation payout (100% + bonus + tip) must stay below MCR so liquidations are solvent
	payout, ok := fp.AddU64(fp.BpsScale, liqExtra)
	if !ok || payout > c.MCRBps {
		return ErrInvalidConfig
	}
	if c.MinRateBps == 0 || c.MinRateBps > c.MaxRateBps || c.MaxRateBps > fp.BpsScale {
		return ErrInvalidConfig
	}
	if c.RateCooldownSec < 0 || c.RateCooldownSec > MaxRateCooldownSec {
		return ErrInvalidConfig
	}
	if c.RedeemBaseHalfLifeSec <= 0 {
		return ErrInvalidConfig
	}
	if c.MinRedeemFeeBps > c.MaxRedeemFeeBps || c.MaxRedeemFeeBps > fp.BpsScale {
		return ErrInvalidConfig
	}
	return nil
}

// IsRateInBounds reports whether rateBps lies within the branch band.
func (c BranchConfig) IsRateInBounds(rateBps uint64) bool {
	return rateBps >= c.MinRateBps && rateBps <= c.MaxRateBps
}

// Validate checks that all U128 string fields parse.
func (s BranchState) Validate() error {
	for _, v := range []string{s.BorrowIndex, s.RedistCollPerDebt, s.RedistDebtPerDebt} {
		if !ValidU128(v) {
			return ErrInvalidU128
		}
	}
	if s.ShutdownCollPerAusd != "" && !ValidU128(s.ShutdownCollPerAusd) {
		return ErrInvalidU128
	}
	return nil
}

// Validate enforces PSM bounded-governance invariants (MaxSupplyBps <= 50%, fees <= 5%).
func (c PSMConfig) Validate() error {
	if c.AssetID == "" || c.TokenRegKey == "" || c.OracleFeedID == "" || c.PoRReserveID == "" {
		return ErrInvalidConfig
	}
	if c.TokenDecimals > MaxCollateralDecimals {
		return ErrInvalidConfig
	}
	if c.MinFeedUsd8 == 0 || c.MinFeedUsd8 > fp.PriceScale {
		return ErrInvalidConfig
	}
	if c.FeeInBps > MaxPSMFeeBps || c.FeeOutBps > MaxPSMFeeBps {
		return ErrInvalidConfig
	}
	if c.MaxSupplyBps == 0 || c.MaxSupplyBps > MaxPSMSupplyBps || c.HardCapAusd == 0 {
		return ErrInvalidConfig
	}
	return nil
}

// Validate checks a delegate band against the branch band.
func (d RateDelegateConfig) Validate(branch BranchConfig) error {
	if !d.Enabled {
		return nil
	}
	if d.Delegate == address("") {
		return ErrInvalidConfig
	}
	if d.MinRateBps > d.MaxRateBps || !branch.IsRateInBounds(d.MinRateBps) || !branch.IsRateInBounds(d.MaxRateBps) {
		return ErrRateOutOfBounds
	}
	return nil
}

// CanSetRate reports whether caller may set newRateBps through the delegate path.
func (d RateDelegateConfig) CanSetRate(caller address, newRateBps uint64) bool {
	return d.Enabled && caller == d.Delegate && newRateBps >= d.MinRateBps && newRateBps <= d.MaxRateBps
}

// Validate checks the vault's U128 snapshot strings.
func (v Vault) Validate() error {
	if !ValidU128(v.RedistCollSnapshot) || !ValidU128(v.RedistDebtSnapshot) {
		return ErrInvalidU128
	}
	return nil
}

// Validate checks the deposit's U128 snapshot strings.
func (d SPDeposit) Validate() error {
	if !ValidU128(d.SnapshotP) || !ValidU128(d.SnapshotS) || !ValidU128(d.SnapshotB) {
		return ErrInvalidU128
	}
	return nil
}
