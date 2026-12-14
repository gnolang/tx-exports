// Package psm implements the aUSD Capped Peg Stability Module (TECHNICAL_SPEC §3.6).
//
// Security and governance invariants:
//   - Four simultaneous SwapIn gates: (1) global & per-asset pause, (2) por_guard
//     bridge solvency (por_v2.AssertMintAllowed(reserveID, 0)), (3) por_guard
//     stablecoin depeg guard (>= MinFeedUsd8, e.g. $0.985) + Oracle Safe Mode,
//     and (4) dynamic supply cap (MaxSupplyBps <= 50%, launch 25%) & HardCapAusd.
//   - Asymmetric exit safety: SwapOutFromAUSD stays open even when PausedIn is
//     true, the stablecoin depegs, or the PoR bridge circuit breaker trips; only
//     global emergency pause or per-asset PausedOut blocks SwapOut.
//   - Zero admin backdoor (TECHNICAL_SPEC §4.7): no entrypoint lets admin or
//     guardian withdraw PSM custody collateral. SweepFees transfers ONLY accrued
//     aUSD swap fees to protocolReserveAddr.
package psm

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/ausd"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/oracle_adapter"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/por_guard"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	// DefaultInitialAdmin is used when the deployer address is not a valid user address.
	DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	// maxInt64 bounds amounts passed to int64 GRC-20 APIs.
	maxInt64 uint64 = 1<<63 - 1
)

// AssetRecord holds configuration and accounting state for a single PSM collateral asset.
type AssetRecord struct {
	Config               types.PSMConfig
	MintedAusd           uint64 // gross aUSD minted against this asset, less net aUSD burned on SwapOut (6 dec)
	CustodyBalance       uint64 // collateral tokens held in custody for SwapOut (TokenDecimals)
	HourlyMintedUsed     uint64 // leaky-bucket 1h mint velocity accumulator (6 dec)
	LastMintVelocityTime int64  // last velocity bucket update unix seconds
}

var (
	selfAddr            address
	admin               address
	pendingAdmin        address
	guardian            address
	protocolReserveAddr address
	paused              bool

	assets          avl.Tree // assetID -> *AssetRecord
	totalMintedAusd uint64
	accruedFeesAusd uint64

	supplyRefWindowSec int64 = types.DefaultPSMSupplyRefWindowSec
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	guardian = deployer
	protocolReserveAddr = deployer
}

// ---------------------------------------------------------------- access & helpers

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func mustGetAsset(assetID string) *AssetRecord {
	v := assets.Get(assetID)
	if v == nil {
		panic(types.ErrPSMAssetNotFound)
	}
	return v.(*AssetRecord)
}

func mustInt64(v uint64) int64 {
	if v > maxInt64 {
		panic(types.ErrOverflow)
	}
	return int64(v)
}

func effectiveSupplyAt(now int64) uint64 {
	_ = now
	raw := ausd.TotalSupply()
	if raw <= 0 {
		return 0
	}
	live := uint64(raw)
	if supplyRefWindowSec <= 0 {
		return live
	}
	// Backed by ausd's on-chain supply-time integral TWAP (H-01):
	// same-block flash mints contribute zero weight even after an arbitrarily long idle window.
	return fp.MinU64(live, ausd.TotalSupplyTWAP(supplyRefWindowSec))
}

func syncSupplyRef(cur realm, now int64) uint64 {
	ausd.PokeSupplyTWAP(cross(cur))
	return effectiveSupplyAt(now)
}

// checkMintVelocity evaluates a linear 1-hour leaky bucket without mutating rec until transfers succeed.
func checkMintVelocity(used uint64, lastTime int64, maxHourly, amount uint64, now int64) (uint64, int64, bool) {
	if maxHourly == 0 || amount == 0 {
		return used, lastTime, true
	}
	if lastTime == 0 {
		if amount > maxHourly {
			return 0, 0, false
		}
		return amount, now, true
	}
	curUsed := used
	if now > lastTime {
		dt := now - lastTime
		if dt >= types.MintVelocityWindowSec {
			curUsed = 0
		} else {
			decayed, ok := fp.MulDiv64Floor(maxHourly, uint64(dt), uint64(types.MintVelocityWindowSec))
			if !ok {
				curUsed = 0
			} else {
				curUsed = fp.SatSubU64(curUsed, decayed)
			}
		}
	} else {
		now = lastTime
	}
	nextUsed, ok := fp.AddU64(curUsed, amount)
	if !ok || nextUsed > maxHourly {
		return 0, 0, false
	}
	return nextUsed, now, true
}

func effectiveFeeInBpsFor(baseFeeBps, priceUsd8 uint64) uint64 {
	eff := baseFeeBps
	if priceUsd8 > 0 && priceUsd8 < fp.PriceScale {
		discountBps, ok := fp.MulDiv64Ceil(fp.PriceScale-priceUsd8, fp.BpsScale, fp.PriceScale)
		if !ok {
			panic(types.ErrOverflow)
		}
		eff, ok = fp.AddU64(baseFeeBps, discountBps)
		if !ok || eff >= fp.BpsScale {
			panic(types.ErrInvalidAmount)
		}
	}
	return eff
}

func effectiveCapFor(cfg types.PSMConfig) uint64 {
	supply := effectiveSupplyAt(time.Now().Unix())
	if supply == 0 {
		return 0
	}
	dynCap, ok := fp.MulDiv64Floor(supply, cfg.MaxSupplyBps, fp.BpsScale)
	if !ok {
		panic(types.ErrOverflow)
	}
	return fp.MinU64(cfg.HardCapAusd, dynCap)
}

func configureAsset(cfg types.PSMConfig) {
	if err := cfg.Validate(); err != nil {
		panic(err)
	}
	if cfg.HardCapAusd > maxInt64 {
		panic(types.ErrInvalidConfig)
	}
	if cfg.TokenRegKey == ausd.GetRegistryKey() {
		panic(types.ErrInvalidConfig)
	}
	tok := grc20reg.Get(cfg.TokenRegKey)
	if tok == nil || tok.GetDecimals() != int(cfg.TokenDecimals) {
		panic(types.ErrInvalidConfig)
	}

	// M-02: Bound aggregate MaxSupplyBps across all configured PSM assets to <= MaxPSMSupplyBps (50%).
	totalMaxSupplyBps := cfg.MaxSupplyBps
	assets.Iterate("", "", func(id string, val any) bool {
		if id == cfg.AssetID {
			return false
		}
		var ok bool
		totalMaxSupplyBps, ok = fp.AddU64(totalMaxSupplyBps, val.(*AssetRecord).Config.MaxSupplyBps)
		if !ok {
			totalMaxSupplyBps = fp.BpsScale
			return true
		}
		return false
	})
	if totalMaxSupplyBps > types.MaxPSMSupplyBps {
		panic(types.ErrInvalidConfig)
	}

	if existing := assets.Get(cfg.AssetID); existing != nil {
		rec := existing.(*AssetRecord)
		if (rec.CustodyBalance > 0 || rec.MintedAusd > 0) &&
			(cfg.TokenRegKey != rec.Config.TokenRegKey || cfg.TokenDecimals != rec.Config.TokenDecimals) {
			panic(types.ErrInvalidConfig)
		}
		rec.Config = cfg
	} else {
		assets.Set(cfg.AssetID, &AssetRecord{Config: cfg})
	}

	chain.Emit(
		"PSMAssetConfigured",
		"asset_id", cfg.AssetID,
		"token_reg_key", cfg.TokenRegKey,
		"oracle_feed_id", cfg.OracleFeedID,
		"por_reserve_id", cfg.PoRReserveID,
		"min_feed_usd8", strconv.FormatUint(cfg.MinFeedUsd8, 10),
		"fee_in_bps", strconv.FormatUint(cfg.FeeInBps, 10),
		"fee_out_bps", strconv.FormatUint(cfg.FeeOutBps, 10),
		"hard_cap_ausd", strconv.FormatUint(cfg.HardCapAusd, 10),
		"max_supply_bps", strconv.FormatUint(cfg.MaxSupplyBps, 10),
		"paused_in", strconv.FormatBool(cfg.PausedIn),
		"paused_out", strconv.FormatBool(cfg.PausedOut),
	)
}

// ---------------------------------------------------------------- governance

// ProposeAdmin starts a two-step admin handover (admin only).
func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() {
		panic(types.ErrInvalidAddress)
	}
	pendingAdmin = candidate
	chain.Emit("AdminProposed", "current", admin.String(), "pending", candidate.String())
}

// AcceptAdmin completes a two-step admin handover; callable only by pendingAdmin.
func AcceptAdmin(cur realm) {
	if pendingAdmin == "" {
		panic(types.ErrNoPendingAdmin)
	}
	caller := cur.Previous().Address()
	if caller != pendingAdmin {
		panic(types.ErrUnauthorized)
	}
	prev := admin
	admin = caller
	pendingAdmin = ""
	chain.Emit("AdminAccepted", "from", prev.String(), "to", admin.String())
}

// CancelPendingAdmin clears a pending admin handover (admin only).
func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = ""
	chain.Emit("AdminProposalCancelled", "by", admin.String())
}

// SetGuardian updates the emergency pause guardian (admin only).
func SetGuardian(cur realm, g address) {
	assertAdmin(cur)
	if !g.IsValid() {
		panic(types.ErrInvalidAddress)
	}
	guardian = g
	chain.Emit("PSMGuardianSet", "guardian", g.String())
}

// SetProtocolReserve updates the recipient of swept aUSD swap fees (admin only).
// Rejects invalid addresses and the PSM realm's own address.
func SetProtocolReserve(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() || addr == selfAddr {
		panic(types.ErrInvalidAddress)
	}
	protocolReserveAddr = addr
	chain.Emit("PSMProtocolReserveSet", "reserve", addr.String())
}

// SetPaused activates global emergency freeze (admin or guardian) or unpauses (admin only).
func SetPaused(cur realm, p bool) {
	caller := cur.Previous().Address()
	if p {
		if caller != admin && caller != guardian {
			panic(types.ErrUnauthorized)
		}
	} else if caller != admin {
		panic(types.ErrUnauthorized)
	}
	paused = p
	chain.Emit("PSMPausedSet", "paused", strconv.FormatBool(p), "by", caller.String())
}

// SetAssetPaused updates per-asset swap direction pause flags.
// Admin may set both flags freely; guardian may only pause SwapIn (pausedIn=true)
// without altering pausedOut.
func SetAssetPaused(cur realm, assetID string, pausedIn, pausedOut bool) {
	rec := mustGetAsset(assetID)
	caller := cur.Previous().Address()
	if caller != admin {
		if caller != guardian || !pausedIn || pausedOut != rec.Config.PausedOut {
			panic(types.ErrUnauthorized)
		}
	}
	rec.Config.PausedIn = pausedIn
	rec.Config.PausedOut = pausedOut
	chain.Emit(
		"PSMAssetPausedSet",
		"asset_id", assetID,
		"paused_in", strconv.FormatBool(pausedIn),
		"paused_out", strconv.FormatBool(pausedOut),
		"by", caller.String(),
	)
}

// ConfigureAsset registers or updates a PSM collateral asset from scalar parameters (admin only).
func ConfigureAsset(
	cur realm,
	assetID, tokenRegKey string,
	tokenDecimals uint8,
	oracleFeedID, porReserveID string,
	minFeedUsd8, feeInBps, feeOutBps, hardCapAusd, maxSupplyBps uint64,
	pausedIn, pausedOut bool,
) {
	assertAdmin(cur)
	configureAsset(types.PSMConfig{
		AssetID:       assetID,
		TokenRegKey:   tokenRegKey,
		TokenDecimals: tokenDecimals,
		OracleFeedID:  oracleFeedID,
		PoRReserveID:  porReserveID,
		MinFeedUsd8:   minFeedUsd8,
		FeeInBps:      feeInBps,
		FeeOutBps:     feeOutBps,
		HardCapAusd:   hardCapAusd,
		MaxSupplyBps:  maxSupplyBps,
		PausedIn:      pausedIn,
		PausedOut:     pausedOut,
	})
}

// ConfigureAssetParams registers or updates an unpaused PSM collateral asset from
// 10 scalar CLI parameters (admin only), aligning with scripts/deploy-onyx.ps1.
func ConfigureAssetParams(
	cur realm,
	assetID, tokenRegKey string,
	tokenDecimals uint8,
	oracleFeedID, porReserveID string,
	minFeedUsd8, feeInBps, feeOutBps, hardCapAusd, maxSupplyBps uint64,
) {
	assertAdmin(cur)
	configureAsset(types.PSMConfig{
		AssetID:       assetID,
		TokenRegKey:   tokenRegKey,
		TokenDecimals: tokenDecimals,
		OracleFeedID:  oracleFeedID,
		PoRReserveID:  porReserveID,
		MinFeedUsd8:   minFeedUsd8,
		FeeInBps:      feeInBps,
		FeeOutBps:     feeOutBps,
		HardCapAusd:   hardCapAusd,
		MaxSupplyBps:  maxSupplyBps,
		PausedIn:      false,
		PausedOut:     false,
	})
}

// ConfigureAssetConfig registers or updates a PSM collateral asset from a PSMConfig struct (admin only).
func ConfigureAssetConfig(cur realm, cfg types.PSMConfig) {
	assertAdmin(cur)
	configureAsset(cfg)
}

// SetSupplyRefWindow configures the upward ramp window for the damped PSM supply cap (admin only, 0..7d).
func SetSupplyRefWindow(cur realm, windowSec int64) {
	assertAdmin(cur)
	if windowSec < 0 || windowSec > types.MaxPSMSupplyRefWindowSec {
		panic(types.ErrInvalidConfig)
	}
	supplyRefWindowSec = windowSec
	chain.Emit("PSMSupplyRefWindowSet", "window_sec", strconv.FormatInt(windowSec, 10))
}

// SetAssetMintVelocityCap configures the 1-hour leaky-bucket mint velocity cap for assetID (0 disables).
func SetAssetMintVelocityCap(cur realm, assetID string, maxHourlyAusd uint64) {
	assertAdmin(cur)
	rec := mustGetAsset(assetID)
	rec.Config.MaxHourlyMintAusd = maxHourlyAusd
	chain.Emit("PSMAssetVelocityCapSet", "asset_id", assetID, "max_hourly_ausd", strconv.FormatUint(maxHourlyAusd, 10))
}

// SyncSupplyReference permissionlessly updates the supply TWAP accumulator.
func SyncSupplyReference(cur realm) uint64 {
	eff := syncSupplyRef(cur, time.Now().Unix())
	chain.Emit("PSMSupplyReferenceSynced", "effective_supply_ausd", strconv.FormatUint(eff, 10))
	return eff
}

// SweepFees transfers ONLY accrued aUSD swap fees to protocolReserveAddr (admin only).
// It never touches PSM custody collateral (zero admin backdoor, TECHNICAL_SPEC §4.7).
func SweepFees(cur realm) uint64 {
	assertAdmin(cur)
	if !protocolReserveAddr.IsValid() || protocolReserveAddr == selfAddr {
		panic(types.ErrInvalidAddress)
	}
	amount := accruedFeesAusd
	if amount == 0 {
		return 0
	}
	bal := ausd.BalanceOf(selfAddr)
	if bal < 0 || uint64(bal) < amount {
		panic(types.ErrInvariantViolation)
	}
	accruedFeesAusd = 0
	ausd.Transfer(cross(cur), protocolReserveAddr, mustInt64(amount))
	chain.Emit(
		"PSMFeesSwept",
		"to", protocolReserveAddr.String(),
		"amount", strconv.FormatUint(amount, 10),
	)
	return amount
}

// ---------------------------------------------------------------- swap entrypoints

// SwapInToAUSD swaps `amountIn` of a configured bridged stablecoin for aUSD at par
// minus FeeInBps (rounded up). Enforces all four PSM safety gates simultaneously:
//  1. !paused && !cfg.PausedIn
//  2. por_guard.AssertBridgeHealthy(cfg.PoRReserveID)
//  3. por_guard.CheckPSMCollateralPrice >= cfg.MinFeedUsd8 (and !OracleSafeMode)
//  4. asset.MintedAusd + grossAusd <= min(cfg.HardCapAusd, TotalSupply * MaxSupplyBps / 10000)
func SwapInToAUSD(cur realm, assetID string, amountIn, minAusdOut uint64, packedFeedObs string) uint64 {
	// Gate 1: global & per-asset pause.
	if paused {
		panic(types.ErrPaused)
	}
	rec := mustGetAsset(assetID)
	cfg := rec.Config
	if cfg.PausedIn {
		panic(types.ErrPSMPaused)
	}
	if amountIn == 0 || amountIn > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic(types.ErrInvalidAddress)
	}

	// Gate 2: PoR bridge solvency + same-block GRC-20 TotalSupply <= attested reserves check (ECON-04).
	por_guard.AssertBridgeHealthyWithSupply(cfg.PoRReserveID, cfg.TokenRegKey)

	// Gate 3: stablecoin depeg guard (>= MinFeedUsd8) & Oracle Safe Mode.
	priceUsd8 := por_guard.CheckPSMCollateralPrice(cross(cur), cfg.OracleFeedID, packedFeedObs, cfg.MinFeedUsd8)
	oracle_adapter.AssertDebtExpansionAllowed(cfg.OracleFeedID)

	// Normalize collateral to 6-decimal aUSD (floor), charging base fee + dynamic soft-depeg surcharge (ceil).
	effFeeBps := effectiveFeeInBpsFor(cfg.FeeInBps, priceUsd8)
	grossAusd, ok := fp.NormalizeToScale(amountIn, cfg.TokenDecimals, types.AusdDecimals, false)
	if !ok {
		panic(types.ErrOverflow)
	}
	if grossAusd == 0 || grossAusd > maxInt64 {
		if grossAusd > maxInt64 {
			panic(types.ErrOverflow)
		}
		panic(types.ErrInvalidAmount)
	}
	feeAusd, ok := fp.MulDiv64Ceil(grossAusd, effFeeBps, fp.BpsScale)
	if !ok {
		panic(types.ErrOverflow)
	}
	netAusd, ok := fp.SubU64(grossAusd, feeAusd)
	if !ok || netAusd == 0 {
		panic(types.ErrInvalidAmount)
	}
	if netAusd < minAusdOut {
		panic(types.ErrSlippage)
	}

	// Gate 4: dynamic supply cap, HardCapAusd, global multi-asset cap (M-02), and 1h velocity cap (ECON-04).
	newMinted, ok := fp.AddU64(rec.MintedAusd, grossAusd)
	if !ok {
		panic(types.ErrOverflow)
	}
	if newMinted > effectiveCapFor(cfg) {
		panic(types.ErrPSMCapExceeded)
	}

	newTotalMinted, ok := fp.AddU64(totalMintedAusd, grossAusd)
	if !ok {
		panic(types.ErrOverflow)
	}
	now := time.Now().Unix()
	globalEffSupply := effectiveSupplyAt(now)
	globalCap, okGC := fp.MulDiv64Floor(globalEffSupply, types.MaxPSMSupplyBps, fp.BpsScale)
	if !okGC || newTotalMinted > globalCap {
		panic(types.ErrPSMCapExceeded)
	}
	nextVelUsed, nextVelTime, okVel := checkMintVelocity(rec.HourlyMintedUsed, rec.LastMintVelocityTime, cfg.MaxHourlyMintAusd, grossAusd, now)
	if !okVel {
		panic(types.ErrMintVelocityExceeded)
	}
	newCustody, ok := fp.AddU64(rec.CustodyBalance, amountIn)
	if !ok || newCustody > maxInt64 {
		panic(types.ErrOverflow)
	}
	newAccruedFees, ok := fp.AddU64(accruedFeesAusd, feeAusd)
	if !ok || newAccruedFees > maxInt64 {
		panic(types.ErrOverflow)
	}

	// Verify aUSD mintability before pulling caller collateral so a failing mint
	// cannot leave half-applied token transfers in revive-based tests.
	if !ausd.IsMinter(selfAddr) {
		panic(types.ErrUnauthorized)
	}
	if ausd.MintPaused() {
		panic(types.ErrMintPaused)
	}
	if grossAusd > ausd.MintHeadroom() {
		panic(types.ErrGlobalCapExceeded)
	}

	// Pull collateral with pre/post balance-delta verification.
	tok := grc20reg.MustGet(cfg.TokenRegKey)
	preBal := tok.BalanceOf(selfAddr)
	grc20reg.TransferFrom(0, cur, cfg.TokenRegKey, caller, selfAddr, int64(amountIn))
	postBal := tok.BalanceOf(selfAddr)
	if postBal < preBal || uint64(postBal-preBal) != amountIn {
		panic(types.ErrFundsNotReceived)
	}

	// Update accounting, sync supply TWAP reference, commit velocity bucket, and mint netAusd + feeAusd.
	syncSupplyRef(cur, now)
	rec.MintedAusd = newMinted
	rec.CustodyBalance = newCustody
	rec.HourlyMintedUsed = nextVelUsed
	rec.LastMintVelocityTime = nextVelTime
	totalMintedAusd = newTotalMinted
	accruedFeesAusd = newAccruedFees

	ausd.Mint(cross(cur), caller, int64(netAusd))
	if feeAusd > 0 {
		ausd.Mint(cross(cur), selfAddr, int64(feeAusd))
	}

	chain.Emit(
		"PSMSwapIn",
		"asset_id", assetID,
		"caller", caller.String(),
		"amount_in", strconv.FormatUint(amountIn, 10),
		"gross_ausd", strconv.FormatUint(grossAusd, 10),
		"fee_ausd", strconv.FormatUint(feeAusd, 10),
		"net_ausd", strconv.FormatUint(netAusd, 10),
		"eff_fee_in_bps", strconv.FormatUint(effFeeBps, 10),
		"price_usd8", strconv.FormatUint(priceUsd8, 10),
	)
	return netAusd
}

// SwapOutFromAUSD burns aUSD (net of FeeOutBps, rounded up) and releases PSM custody
// collateral at par. Intentionally stays OPEN even if cfg.PausedIn is true, the
// collateral stablecoin depegs, or the PoR bridge circuit breaker trips; blocked
// only by global `paused` or `cfg.PausedOut`.
func SwapOutFromAUSD(cur realm, assetID string, ausdIn, minAssetOut uint64) uint64 {
	if paused {
		panic(types.ErrPaused)
	}
	rec := mustGetAsset(assetID)
	cfg := rec.Config
	if cfg.PausedOut {
		panic(types.ErrPSMPaused)
	}
	if ausdIn == 0 || ausdIn > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic(types.ErrInvalidAddress)
	}

	feeAusd, ok := fp.MulDiv64Ceil(ausdIn, cfg.FeeOutBps, fp.BpsScale)
	if !ok {
		panic(types.ErrOverflow)
	}
	netAusd, ok := fp.SubU64(ausdIn, feeAusd)
	if !ok || netAusd == 0 {
		panic(types.ErrInvalidAmount)
	}
	assetOut, ok := fp.NormalizeToScale(netAusd, types.AusdDecimals, cfg.TokenDecimals, false)
	if !ok {
		panic(types.ErrOverflow)
	}
	if assetOut == 0 || assetOut > maxInt64 {
		if assetOut > maxInt64 {
			panic(types.ErrOverflow)
		}
		panic(types.ErrInvalidAmount)
	}
	if assetOut < minAssetOut {
		panic(types.ErrSlippage)
	}
	if assetOut > rec.CustodyBalance || netAusd > rec.MintedAusd {
		panic(types.ErrInsufficientBalance)
	}
	newCustody, ok := fp.SubU64(rec.CustodyBalance, assetOut)
	if !ok {
		panic(types.ErrUnderflow)
	}
	newMinted, ok := fp.SubU64(rec.MintedAusd, netAusd)
	if !ok {
		panic(types.ErrUnderflow)
	}
	newTotalMinted, ok := fp.SubU64(totalMintedAusd, netAusd)
	if !ok {
		panic(types.ErrUnderflow)
	}
	newAccruedFees, ok := fp.AddU64(accruedFeesAusd, feeAusd)
	if !ok || newAccruedFees > maxInt64 {
		panic(types.ErrOverflow)
	}

	// Pull aUSD with pre/post balance-delta verification.
	preAusd := ausd.BalanceOf(selfAddr)
	ausd.TransferFrom(cross(cur), caller, selfAddr, int64(ausdIn))
	postAusd := ausd.BalanceOf(selfAddr)
	if postAusd < preAusd || uint64(postAusd-preAusd) != ausdIn {
		panic(types.ErrFundsNotReceived)
	}

	// Update accounting, burn netAusd (retaining feeAusd in selfAddr), and send custody tokens.
	rec.CustodyBalance = newCustody
	rec.MintedAusd = newMinted
	totalMintedAusd = newTotalMinted
	accruedFeesAusd = newAccruedFees

	ausd.Burn(cross(cur), int64(netAusd))
	syncSupplyRef(cur, time.Now().Unix())
	grc20reg.Transfer(0, cur, cfg.TokenRegKey, caller, int64(assetOut))

	chain.Emit(
		"PSMSwapOut",
		"asset_id", assetID,
		"caller", caller.String(),
		"ausd_in", strconv.FormatUint(ausdIn, 10),
		"fee_ausd", strconv.FormatUint(feeAusd, 10),
		"net_ausd", strconv.FormatUint(netAusd, 10),
		"asset_out", strconv.FormatUint(assetOut, 10),
	)
	return assetOut
}

// ---------------------------------------------------------------- views & invariants

func Admin() address                  { return admin }
func PendingAdmin() address           { return pendingAdmin }
func Guardian() address               { return guardian }
func ProtocolReserveAddress() address { return protocolReserveAddr }
func Paused() bool                    { return paused }
func TotalMintedAusd() uint64      { return totalMintedAusd }
func AccruedFeesAusd() uint64      { return accruedFeesAusd }
func HasAsset(assetID string) bool { return assets.Has(assetID) }
func EffectiveSupplyAusd() uint64  { return effectiveSupplyAt(time.Now().Unix()) }
func SupplyRefWindowSec() int64    { return supplyRefWindowSec }

// EffectiveFeeInBps returns base FeeInBps plus any dynamic soft-depeg surcharge for priceUsd8 < $1.00.
func EffectiveFeeInBps(assetID string, priceUsd8 uint64) uint64 {
	return effectiveFeeInBpsFor(mustGetAsset(assetID).Config.FeeInBps, priceUsd8)
}

// GetAssetConfig returns a copy of the configured PSMConfig for assetID.
func GetAssetConfig(assetID string) types.PSMConfig {
	return mustGetAsset(assetID).Config
}

// GetAssetCustody returns the recorded custody balance for assetID (0 if unconfigured).
func GetAssetCustody(assetID string) uint64 {
	v := assets.Get(assetID)
	if v == nil {
		return 0
	}
	return v.(*AssetRecord).CustodyBalance
}

// GetAssetMinted returns the recorded minted aUSD for assetID (0 if unconfigured).
func GetAssetMinted(assetID string) uint64 {
	v := assets.Get(assetID)
	if v == nil {
		return 0
	}
	return v.(*AssetRecord).MintedAusd
}

// EffectiveCapAusd returns the live effective mint cap min(HardCapAusd, TotalSupply * MaxSupplyBps / 10000).
func EffectiveCapAusd(assetID string) uint64 {
	return effectiveCapFor(mustGetAsset(assetID).Config)
}

// ExportPSMJSON serializes global PSM state and all configured assets for @ausd/sdk clients.
func ExportPSMJSON() string {
	var b strings.Builder
	b.WriteString(`{"paused":`)
	b.WriteString(strconv.FormatBool(paused))
	b.WriteString(`,"total_minted_ausd":`)
	b.WriteString(strconv.FormatUint(totalMintedAusd, 10))
	b.WriteString(`,"accrued_fees_ausd":`)
	b.WriteString(strconv.FormatUint(accruedFeesAusd, 10))
	b.WriteString(`,"effective_supply_ausd":`)
	b.WriteString(strconv.FormatUint(EffectiveSupplyAusd(), 10))
	b.WriteString(`,"supply_ref_window_sec":`)
	b.WriteString(strconv.FormatInt(supplyRefWindowSec, 10))
	b.WriteString(`,"assets":[`)

	first := true
	assets.Iterate("", "", func(_ string, v any) bool {
		rec := v.(*AssetRecord)
		cfg := rec.Config
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(`{"asset_id":"`)
		b.WriteString(types_v2.EscapeJSON(cfg.AssetID))
		b.WriteString(`","token_decimals":`)
		b.WriteString(strconv.Itoa(int(cfg.TokenDecimals)))
		b.WriteString(`,"oracle_feed_id":"`)
		b.WriteString(types_v2.EscapeJSON(cfg.OracleFeedID))
		b.WriteString(`","por_reserve_id":"`)
		b.WriteString(types_v2.EscapeJSON(cfg.PoRReserveID))
		b.WriteString(`","min_feed_usd8":`)
		b.WriteString(strconv.FormatUint(cfg.MinFeedUsd8, 10))
		b.WriteString(`,"fee_in_bps":`)
		b.WriteString(strconv.FormatUint(cfg.FeeInBps, 10))
		b.WriteString(`,"fee_out_bps":`)
		b.WriteString(strconv.FormatUint(cfg.FeeOutBps, 10))
		b.WriteString(`,"hard_cap_ausd":`)
		b.WriteString(strconv.FormatUint(cfg.HardCapAusd, 10))
		b.WriteString(`,"max_supply_bps":`)
		b.WriteString(strconv.FormatUint(cfg.MaxSupplyBps, 10))
		b.WriteString(`,"paused_in":`)
		b.WriteString(strconv.FormatBool(cfg.PausedIn))
		b.WriteString(`,"paused_out":`)
		b.WriteString(strconv.FormatBool(cfg.PausedOut))
		b.WriteString(`,"minted_ausd":`)
		b.WriteString(strconv.FormatUint(rec.MintedAusd, 10))
		b.WriteString(`,"custody_balance":`)
		b.WriteString(strconv.FormatUint(rec.CustodyBalance, 10))
		b.WriteByte('}')
		return false
	})

	b.WriteString(`]}`)
	return b.String()
}

// CheckInvariants verifies PSM accounting conservation, par backing of minted aUSD,
// physical GRC-20 custody solvency, and physical aUSD fee reserve solvency.
func CheckInvariants() error {
	var sumMinted uint64
	tokenCustody := make(map[string]uint64)
	var invErr error

	assets.Iterate("", "", func(_ string, v any) bool {
		rec := v.(*AssetRecord)
		if err := rec.Config.Validate(); err != nil {
			invErr = types.ErrInvariantViolation
			return true
		}
		var ok bool
		sumMinted, ok = fp.AddU64(sumMinted, rec.MintedAusd)
		if !ok {
			invErr = types.ErrInvariantViolation
			return true
		}
		custodyAusd, ok := fp.NormalizeToScale(rec.CustodyBalance, rec.Config.TokenDecimals, types.AusdDecimals, false)
		if !ok || custodyAusd < rec.MintedAusd {
			invErr = types.ErrInvariantViolation
			return true
		}
		prev := tokenCustody[rec.Config.TokenRegKey]
		tokenCustody[rec.Config.TokenRegKey], ok = fp.AddU64(prev, rec.CustodyBalance)
		if !ok {
			invErr = types.ErrInvariantViolation
			return true
		}
		return false
	})
	if invErr != nil {
		return invErr
	}
	if sumMinted != totalMintedAusd {
		return types.ErrInvariantViolation
	}

	for tokenKey, need := range tokenCustody {
		tok := grc20reg.Get(tokenKey)
		if tok == nil {
			return types.ErrInvariantViolation
		}
		bal := tok.BalanceOf(selfAddr)
		if bal < 0 || uint64(bal) < need {
			return types.ErrInvariantViolation
		}
	}

	ausdBal := ausd.BalanceOf(selfAddr)
	if ausdBal < 0 || uint64(ausdBal) < accruedFeesAusd {
		return types.ErrInvariantViolation
	}
	return nil
}

// Render displays a GnoWeb overview of the aUSD Capped PSM and all configured assets.
func Render(path string) string {
	if strings.TrimSpace(path) == "json" {
		return ExportPSMJSON()
	}
	var b strings.Builder
	b.WriteString("# aUSD Capped PSM\n\n")
	b.WriteString("- **Paused:** " + strconv.FormatBool(paused) + "\n")
	b.WriteString("- **Total Minted:** " + types_v2.FormatFixed(totalMintedAusd, types.AusdDecimals) + " aUSD\n")
	b.WriteString("- **Accrued Fees:** " + types_v2.FormatFixed(accruedFeesAusd, types.AusdDecimals) + " aUSD\n")
	b.WriteString("- **Admin:** `" + admin.String() + "`\n")
	if pendingAdmin != "" {
		b.WriteString("- **Pending Admin:** `" + pendingAdmin.String() + "`\n")
	}
	b.WriteString("- **Guardian:** `" + guardian.String() + "`\n")
	b.WriteString("- **Protocol Reserve:** `" + protocolReserveAddr.String() + "`\n\n")
	b.WriteString("| Asset | Oracle Feed | PoR Reserve | Depeg Floor | Fees (In/Out) | Minted / Cap (aUSD) | Custody | Paused (In/Out) |\n")
	b.WriteString("| :--- | :--- | :--- | ---: | ---: | ---: | ---: | :---: |\n")
	if assets.Size() == 0 {
		b.WriteString("| _none_ | - | - | - | - | - | - | - |\n")
		return b.String()
	}
	assets.Iterate("", "", func(_ string, v any) bool {
		rec := v.(*AssetRecord)
		cfg := rec.Config
		porOK, porReason := por_guard.IsBridgeHealthy(cfg.PoRReserveID)
		porLabel := cfg.PoRReserveID + " (OK)"
		if !porOK {
			porLabel = cfg.PoRReserveID + " (" + porReason + ")"
		}
		safe, safeReason := oracle_adapter.SafeModeStatus(cfg.OracleFeedID)
		feedLabel := cfg.OracleFeedID
		if safe {
			feedLabel += " (SAFE:" + safeReason + ")"
		}
		capAusd := effectiveCapFor(cfg)
		b.WriteString("| " + cfg.AssetID + " | " + feedLabel + " | " + porLabel + " | $" +
			types_v2.FormatFixed(cfg.MinFeedUsd8, types.PriceDecimals) + " | " +
			strconv.FormatUint(cfg.FeeInBps, 10) + "/" + strconv.FormatUint(cfg.FeeOutBps, 10) + " bps | " +
			types_v2.FormatFixed(rec.MintedAusd, types.AusdDecimals) + " / " +
			types_v2.FormatFixed(capAusd, types.AusdDecimals) + " | " +
			types_v2.FormatFixed(rec.CustodyBalance, cfg.TokenDecimals) + " | " +
			strconv.FormatBool(cfg.PausedIn) + "/" + strconv.FormatBool(cfg.PausedOut) + " |\n")
		return false
	})
	return b.String()
}
