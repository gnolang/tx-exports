// Package swap_desk_v2 provides an oracle-priced, aged-inventory swap desk
// pairing aUSD against AstroLend collateral assets (wETH, ugnot, sALP, ALP)
// for 1-click atomic Flash-Looping and Deleverage via router_v1.
//
// Critical Invariant: swap_desk_v2 NEVER mints sALP/ALP directly; inventory is
// funded via TransferFrom so lp_vault.LastDepositTime(selfAddr) stays 0 cleanly.
package swap_desk_v3

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-astro000/astrolend_beta/fp"
	"gno.land/p/nym-astro000/astrolend_beta/math"
	"gno.land/p/nym-astro000/astrolend_beta/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/nym-astro000/astrolend_beta/adp_perp_lp_v2"
	"gno.land/r/nym-astro000/astrolend_beta/oracle_adapter_v3"
	"gno.land/r/nym-astro000/astroperp_v2/lp_vault"
	"gno.land/r/nym-astro000/astrousd_beta/ausd"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	DefaultFallbackAdminPath = "gno.land/r/nym-astro000/astrolend_beta/governance"
	DefaultSpreadBps         = uint64(50)  // 0.50% swap spread (RTR-H3 hardening)
	MaxSpreadBps             = uint64(300) // 3.00% ceiling
	maxInt64                 = uint64(1<<63 - 1)
)

type DeskAsset struct {
	AssetID            string
	Kind               types.AssetKind
	TokenKey           string
	Decimals           uint8
	FeedID             string
	OracleSource       string // "adapter" | "perp_nav"
	PoRReserveID       string // optional PoR reserve ID ("" skips asset reserve check)
	SpreadBps          uint64
	MaxSwapAusd        uint64
	MaxEpochVolumeAusd uint64 // 0 = fallback to MaxSwapAusd * 5 or unlimited if MaxSwapAusd == 0
	EpochStart         int64
	EpochUsedAusd      uint64
	Enabled            bool
}

var (
	selfAddr         address
	admin            address
	pendingAdmin     address
	guardian         address
	ausdFeedID       string
	ausdPoRReserveID string
	deskMaxAgeSec    int64
	epochDurationSec int64
	paused           bool
	reentrancyDepth  int

	authorizedCallers avl.Tree // address -> bool (router_v3, adp_astrolock_v2, etc.)
	assets            avl.Tree // assetID -> *DeskAsset
	assetOrder        []string

	expectedAusd   uint64
	expectedUgnot  uint64
	expectedAssets avl.Tree // assetID -> uint64 (GRC-20 & sALP/ALP)
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = chain.PackageAddress(DefaultFallbackAdminPath)
	}
	admin = deployer
	guardian = deployer
	ausdFeedID = "AUSD/USD"
	ausdPoRReserveID = ""
	deskMaxAgeSec = 45
	epochDurationSec = 300
}


func isSeniorPerpKey(k string) bool { return k == "salp" || k == "salp_v2" }
func isJuniorPerpKey(k string) bool { return k == "alp" || k == "alp_v2" }

func Address() address                     { return selfAddr }
func Admin() address                       { return admin }
func PendingAdmin() address                { return pendingAdmin }
func IsPaused() bool                       { return paused }
func IsCallerAuthorized(addr address) bool { v := authorizedCallers.Get(addr.String()); return v != nil && v.(bool) }

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func assertAdminOrGuardian(cur realm) {
	c := cur.Previous().Address()
	if c != admin && c != guardian {
		panic(types.ErrUnauthorized)
	}
}

func assertAuthorizedCaller(cur realm) {
	caller := cur.Previous().Address()
	if !IsCallerAuthorized(caller) {
		panic(types.ErrUnauthorized)
	}
}

func rejectUnexpectedSend(cur realm) {
	// Only enforce against direct user calls; cross-realm callers (e.g. router_v3.LeverageLong
	// accepting native ugnot collateral from OriginCaller) share the same tx OriginSend.
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic(types.ErrInvalidAmount)
	}
}

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() || candidate == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = candidate
	chain.Emit("AdminProposed", "admin", admin.String(), "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
	if !pendingAdmin.IsValid() || cur.Previous().Address() != pendingAdmin {
		panic(types.ErrUnauthorized)
	}
	old := admin
	admin = pendingAdmin
	pendingAdmin = address("")
	chain.Emit("AdminAccepted", "old", old.String(), "new", admin.String())
}

func enterNonReentrant() {
	if reentrancyDepth != 0 {
		panic(types.ErrReentrancy)
	}
	reentrancyDepth = 1
}

func exitNonReentrant() {
	reentrancyDepth = 0
}

func mustInt64(v uint64) int64 {
	if v > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	return int64(v)
}

func getAsset(assetID string) *DeskAsset {
	v := assets.Get(assetID)
	if v == nil {
		return nil
	}
	return v.(*DeskAsset)
}

func mustGetEnabledAsset(assetID string) *DeskAsset {
	a := getAsset(assetID)
	if a == nil || !a.Enabled {
		panic(types.ErrUnlistedModule)
	}
	return a
}

func getInv(assetID string) uint64 {
	v := expectedAssets.Get(assetID)
	if v == nil {
		return 0
	}
	return v.(uint64)
}

func setInv(assetID string, val uint64) {
	if val == 0 {
		expectedAssets.Remove(assetID)
		return
	}
	expectedAssets.Set(assetID, val)
}

func SetGuardian(cur realm, g address) {
	assertAdmin(cur)
	if !g.IsValid() {
		panic(types.ErrInvalidConfig)
	}
	guardian = g
}

func SetPaused(cur realm, p bool) {
	if !p {
		assertAdmin(cur)
	} else {
		assertAdminOrGuardian(cur)
	}
	paused = p
	chain.Emit("SwapDeskPaused", "paused", strconv.FormatBool(p))
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = address("")
}

func SetDeskRiskParams(cur realm, maxAgeSec, epochDurSec int64, ausdPorID string) {
	assertAdmin(cur)
	if maxAgeSec < 10 || maxAgeSec > 300 || epochDurSec < 30 || epochDurSec > 86_400 {
		panic(types.ErrInvalidConfig)
	}
	deskMaxAgeSec = maxAgeSec
	epochDurationSec = epochDurSec
	ausdPoRReserveID = ausdPorID
	chain.Emit("SwapDeskRiskParamsUpdated", "max_age_sec", strconv.FormatInt(maxAgeSec, 10), "epoch_dur_sec", strconv.FormatInt(epochDurSec, 10))
}

func ConfigureAssetRisk(cur realm, assetID, porReserveID string, maxEpochVolAusd uint64) {
	assertAdmin(cur)
	cfg := getAsset(assetID)
	if cfg == nil {
		panic(types.ErrUnlistedModule)
	}
	cfg.PoRReserveID = porReserveID
	cfg.MaxEpochVolumeAusd = maxEpochVolAusd
	chain.Emit("SwapDeskAssetRiskUpdated", "asset_id", assetID, "por_reserve_id", porReserveID, "max_epoch_ausd", strconv.FormatUint(maxEpochVolAusd, 10))
}

func SetAusdFeedID(cur realm, feedID string) {
	assertAdmin(cur)
	if feedID == "" {
		panic(types.ErrInvalidConfig)
	}
	ausdFeedID = feedID
}

func AuthorizeCaller(cur realm, callerAddr address, allowed bool) {
	assertAdmin(cur)
	if !callerAddr.IsValid() {
		panic(types.ErrInvalidConfig)
	}
	if !allowed {
		authorizedCallers.Remove(callerAddr.String())
		return
	}
	authorizedCallers.Set(callerAddr.String(), true)
}

func ConfigureAsset(
	cur realm,
	assetID string,
	kind uint8,
	tokenKey string,
	decimals uint8,
	feedID string,
	oracleSource string,
	spreadBps uint64,
	maxSwapAusd uint64,
	enabled bool,
) {
	assertAdmin(cur)
	k := types.AssetKind(kind)
	if assetID == "" || feedID == "" || spreadBps > MaxSpreadBps {
		panic(types.ErrInvalidConfig)
	}
	if oracleSource != "adapter" && oracleSource != "perp_nav" {
		panic(types.ErrInvalidConfig)
	}
	switch k {
	case types.AssetNativeUgnot:
		if decimals != 6 {
			panic(types.ErrInvalidConfig)
		}
	case types.AssetGRC20:
		tok := grc20reg.Get(tokenKey)
		if tok == nil || uint8(tok.GetDecimals()) != decimals || tokenKey == ausd.RegistryKey {
			panic(types.ErrInvalidConfig)
		}
	case types.AssetCustomAdapter:
		if (!isSeniorPerpKey(tokenKey) && !isJuniorPerpKey(tokenKey)) || decimals != 6 {
			panic(types.ErrInvalidConfig)
		}
	default:
		panic(types.ErrInvalidConfig)
	}

	var porID string
	var maxEpochVol uint64
	var epochStart int64
	var epochUsed uint64
	if prev := getAsset(assetID); prev != nil {
		if prev.Kind != k || prev.TokenKey != tokenKey || prev.Decimals != decimals {
			hasInv := false
			if prev.Kind == types.AssetNativeUgnot {
				hasInv = expectedUgnot > 0
			} else {
				hasInv = getInv(assetID) > 0
			}
			if hasInv {
				panic(types.ErrInvalidConfig)
			}
		}
		porID = prev.PoRReserveID
		maxEpochVol = prev.MaxEpochVolumeAusd
		epochStart = prev.EpochStart
		epochUsed = prev.EpochUsedAusd
	} else {
		assetOrder = append(assetOrder, assetID)
	}
	assets.Set(assetID, &DeskAsset{
		AssetID:            assetID,
		Kind:               k,
		TokenKey:           tokenKey,
		Decimals:           decimals,
		FeedID:             feedID,
		OracleSource:       oracleSource,
		PoRReserveID:       porID,
		SpreadBps:          spreadBps,
		MaxSwapAusd:        maxSwapAusd,
		MaxEpochVolumeAusd: maxEpochVol,
		EpochStart:         epochStart,
		EpochUsedAusd:      epochUsed,
		Enabled:            enabled,
	})
	chain.Emit("SwapDeskAssetConfigured", "asset_id", assetID, "feed_id", feedID, "enabled", strconv.FormatBool(enabled))
}

// ---------------------------------------------------------------- Liquidity Funding & Withdrawals

func FundAusd(cur realm, amount uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if amount == 0 {
		panic(types.ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	tok := grc20reg.MustGet(ausd.RegistryKey)
	pre := tok.BalanceOf(selfAddr)
	grc20reg.TransferFrom(0, cur, ausd.RegistryKey, caller, selfAddr, mustInt64(amount))
	post := tok.BalanceOf(selfAddr)
	if post < pre || uint64(post-pre) != amount {
		panic(types.ErrInvalidAmount)
	}
	next, ok := fp.AddU64(expectedAusd, amount)
	if !ok {
		panic(types.ErrInvalidAmount)
	}
	expectedAusd = next
	chain.Emit("SwapDeskAusdFunded", "caller", caller.String(), "amount", strconv.FormatUint(amount, 10))
}

func FundAsset(cur realm, assetID string, amount uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	if amount == 0 {
		panic(types.ErrInvalidAmount)
	}
	cfg := mustGetEnabledAsset(assetID)
	if cfg.Kind != types.AssetNativeUgnot {
		rejectUnexpectedSend(cur)
	}
	caller := cur.Previous().Address()
	pullAssetFrom(cur, cfg, caller, amount)
	chain.Emit("SwapDeskAssetFunded", "asset_id", assetID, "caller", caller.String(), "amount", strconv.FormatUint(amount, 10))
}

func WithdrawAusd(cur realm, to address, amount uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if amount == 0 || !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	if amount > expectedAusd {
		panic(types.ErrInsufficientLiq)
	}
	expectedAusd -= amount
	grc20reg.Transfer(0, cur, ausd.RegistryKey, to, mustInt64(amount))
}

func WithdrawAsset(cur realm, assetID string, to address, amount uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if amount == 0 || !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	cfg := getAsset(assetID)
	if cfg == nil {
		panic(types.ErrUnlistedModule)
	}
	pushAssetTo(cur, cfg, to, amount)
}

func pullAssetFrom(cur realm, cfg *DeskAsset, from address, amount uint64) {
	switch cfg.Kind {
	case types.AssetNativeUgnot:
		amt64 := mustInt64(amount)
		ro := banker.NewReadonlyBanker()
		bal := uint64(ro.GetCoins(selfAddr).AmountOf("ugnot"))
		if cur.Previous().IsUserCall() {
			origSend := unsafe.OriginSend()
			if len(origSend) != 1 || origSend[0].Denom != "ugnot" {
				panic(types.ErrInvalidAmount)
			}
			sent := origSend[0].Amount
			if sent < amt64 {
				panic(types.ErrInvalidAmount)
			}
			reqSent, ok := fp.AddU64(expectedUgnot, uint64(sent))
			if !ok || bal < reqSent {
				panic(types.ErrInvalidAmount)
			}
			expectedUgnot += amount
			if sent > amt64 {
				b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
				b.SendCoins(selfAddr, from, chain.Coins{{Denom: "ugnot", Amount: sent - amt64}})
			}
		} else {
			if v := authorizedCallers.Get(from.String()); v == nil || !v.(bool) {
				panic(types.ErrUnauthorized)
			}
			req, ok := fp.AddU64(expectedUgnot, amount)
			if !ok || bal < req {
				panic(types.ErrInvalidAmount)
			}
			expectedUgnot = req
		}

	case types.AssetGRC20:
		tok := grc20reg.MustGet(cfg.TokenKey)
		pre := tok.BalanceOf(selfAddr)
		grc20reg.TransferFrom(0, cur, cfg.TokenKey, from, selfAddr, mustInt64(amount))
		post := tok.BalanceOf(selfAddr)
		if post < pre || uint64(post-pre) != amount {
			panic(types.ErrInvalidAmount)
		}
		next, ok := fp.AddU64(getInv(cfg.AssetID), amount)
		if !ok {
			panic(types.ErrInvalidAmount)
		}
		setInv(cfg.AssetID, next)

	case types.AssetCustomAdapter:
		if isSeniorPerpKey(cfg.TokenKey) {
			pre := lp_vault.SeniorBalanceOf(selfAddr)
			lp_vault.SeniorTransferFrom(cross(cur), from, selfAddr, mustInt64(amount))
			post := lp_vault.SeniorBalanceOf(selfAddr)
			if post < pre || uint64(post-pre) != amount {
				panic(types.ErrInvalidAmount)
			}
		} else {
			pre := lp_vault.BalanceOf(selfAddr)
			lp_vault.TransferFrom(cross(cur), from, selfAddr, mustInt64(amount))
			post := lp_vault.BalanceOf(selfAddr)
			if post < pre || uint64(post-pre) != amount {
				panic(types.ErrInvalidAmount)
			}
		}
		next, ok := fp.AddU64(getInv(cfg.AssetID), amount)
		if !ok {
			panic(types.ErrInvalidAmount)
		}
		setInv(cfg.AssetID, next)
	}
}

func pushAssetTo(cur realm, cfg *DeskAsset, to address, amount uint64) {
	switch cfg.Kind {
	case types.AssetNativeUgnot:
		if amount > expectedUgnot {
			panic(types.ErrInsufficientLiq)
		}
		expectedUgnot -= amount
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(selfAddr, to, chain.Coins{{Denom: "ugnot", Amount: mustInt64(amount)}})

	case types.AssetGRC20:
		curInv := getInv(cfg.AssetID)
		if amount > curInv {
			panic(types.ErrInsufficientLiq)
		}
		setInv(cfg.AssetID, curInv-amount)
		grc20reg.Transfer(0, cur, cfg.TokenKey, to, mustInt64(amount))

	case types.AssetCustomAdapter:
		curInv := getInv(cfg.AssetID)
		if amount > curInv {
			panic(types.ErrInsufficientLiq)
		}
		setInv(cfg.AssetID, curInv-amount)
		if isSeniorPerpKey(cfg.TokenKey) {
			lp_vault.SeniorTransfer(cross(cur), to, mustInt64(amount))
		} else {
			lp_vault.Transfer(cross(cur), to, mustInt64(amount))
		}
	}
}

// ---------------------------------------------------------------- Oracle-Priced Atomic Swaps

func splitObsPair(packedObs string) (string, string) {
	idx := strings.Index(packedObs, "||")
	if idx < 0 {
		return packedObs, ""
	}
	return packedObs[:idx], packedObs[idx+2:]
}

func checkAndRecordEpochVolume(cfg *DeskAsset, ausdAmt uint64) {
	effCap := cfg.MaxEpochVolumeAusd
	if effCap == 0 && cfg.MaxSwapAusd > 0 {
		if cfg.MaxSwapAusd <= fp.MaxUint64/5 {
			effCap = cfg.MaxSwapAusd * 5
		}
	}
	if effCap == 0 {
		return
	}
	now := time.Now().Unix()
	if cfg.EpochStart == 0 || now < cfg.EpochStart || now-cfg.EpochStart >= epochDurationSec {
		cfg.EpochStart = now
		cfg.EpochUsedAusd = 0
	}
	next, ok := fp.AddU64(cfg.EpochUsedAusd, ausdAmt)
	if !ok || next > effCap {
		panic(types.ErrBorrowCapExceeded)
	}
	cfg.EpochUsedAusd = next
}

func resolveVerifiedPrices(cur realm, cfg *DeskAsset, packedObs string, isSellToUser bool) (uint64, uint64) {
	if strings.TrimSpace(packedObs) == "" {
		panic(types.ErrStalePrice)
	}
	baseOra := oracle_adapter_v3.OracleHandle()
	if cfg.PoRReserveID != "" {
		baseOra.AssertBridgeHealthy(cfg.PoRReserveID)
	}
	if ausdPoRReserveID != "" {
		baseOra.AssertBridgeHealthy(ausdPoRReserveID)
	}

	assetObs, loanObs := splitObsPair(packedObs)
	// LOW-02: reject "||" splitting into an empty left-hand observation payload.
	if strings.TrimSpace(assetObs) == "" {
		panic(types.ErrStalePrice)
	}
	ausdUSD8, okA := oracle_adapter_v3.VerifyFreshSingleFeed(cross(cur), ausdFeedID, loanObs, deskMaxAgeSec)
	if !okA || ausdUSD8 == 0 {
		panic(types.ErrStalePrice)
	}

	if cfg.OracleSource == "perp_nav" {
		usdcUSD8 := fp.PriceScale
		if guardFeed := adp_perp_lp_v2.DepegGuardFeedID(); guardFeed != "" {
			var okU bool
			usdcUSD8, okU = oracle_adapter_v3.VerifyFreshSingleFeed(cross(cur), guardFeed, assetObs, deskMaxAgeSec)
			if !okU || usdcUSD8 == 0 {
				panic(types.ErrStalePrice)
			}
		}
		ora := adp_perp_lp_v2.OracleHandle()
		if ora.IsSafeMode(cfg.FeedID) || baseOra.IsSafeMode(ausdFeedID) {
			panic(types.ErrOracleSafeMode)
		}
		var assetUSD8 uint64
		var okN bool
		if isSellToUser {
			assetUSD8, okN = adp_perp_lp_v2.QuoteTrancheRawNavUSD8WithMaxAge(isSeniorPerpKey(cfg.TokenKey), usdcUSD8, deskMaxAgeSec)
		} else {
			assetUSD8, okN = adp_perp_lp_v2.QuoteTrancheNavUSD8WithMaxAge(isSeniorPerpKey(cfg.TokenKey), usdcUSD8, deskMaxAgeSec)
		}
		if !okN || assetUSD8 == 0 {
			panic(types.ErrStalePrice)
		}
		return assetUSD8, ausdUSD8
	}

	assetUSD8, okC := oracle_adapter_v3.VerifyFreshSingleFeed(cross(cur), cfg.FeedID, assetObs, deskMaxAgeSec)
	if !okC || assetUSD8 == 0 {
		panic(types.ErrStalePrice)
	}
	if baseOra.IsSafeMode(cfg.FeedID) || baseOra.IsSafeMode(ausdFeedID) {
		panic(types.ErrOracleSafeMode)
	}
	return assetUSD8, ausdUSD8
}

func resolveReadOnlyPrices(cfg *DeskAsset, isSellToUser bool) (uint64, uint64, bool) {
	if cfg.OracleSource == "perp_nav" {
		_, ausdUSD8, staleA := oracle_adapter_v3.OracleHandle().GetPriceReadOnly(ausdFeedID, ausdFeedID)
		usdcUSD8 := fp.PriceScale
		guardStale := false
		if guardFeed := adp_perp_lp_v2.DepegGuardFeedID(); guardFeed != "" {
			g, _, st := oracle_adapter_v3.OracleHandle().GetPriceReadOnly(guardFeed, guardFeed)
			if st || g == 0 {
				guardStale = true
			} else {
				usdcUSD8 = g
			}
		}
		var assetUSD8 uint64
		var okN bool
		if isSellToUser {
			assetUSD8, okN = adp_perp_lp_v2.QuoteTrancheRawNavUSD8(isSeniorPerpKey(cfg.TokenKey), usdcUSD8)
		} else {
			assetUSD8, okN = adp_perp_lp_v2.QuoteTrancheNavUSD8(isSeniorPerpKey(cfg.TokenKey), usdcUSD8)
		}
		safe := adp_perp_lp_v2.OracleHandle().IsSafeMode(cfg.FeedID)
		return assetUSD8, ausdUSD8, staleA || guardStale || !okN || safe
	}
	a, l, stale := oracle_adapter_v3.OracleHandle().GetPriceReadOnly(cfg.FeedID, ausdFeedID)
	return a, l, stale
}

// SwapAusdToAsset converts aUSD -> collateral asset at verified oracle price minus spreadBps.
// Restricted strictly to whitelisted protocol callers (e.g. router_v3, adp_astrolock_v2).
func SwapAusdToAsset(cur realm, assetID string, ausdIn, minAssetOut uint64, packedObs string) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAuthorizedCaller(cur)
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	if ausdIn == 0 {
		panic(types.ErrInvalidAmount)
	}
	cfg := mustGetEnabledAsset(assetID)
	if cfg.MaxSwapAusd > 0 && ausdIn > cfg.MaxSwapAusd {
		panic(types.ErrBorrowCapExceeded)
	}
	checkAndRecordEpochVolume(cfg, ausdIn)

	assetUSD8, ausdUSD8 := resolveVerifiedPrices(cur, cfg, packedObs, true)
	grossOut, ok := math.CollateralValueInLoan(ausdIn, ausdUSD8, assetUSD8, 6, cfg.Decimals)
	if !ok || grossOut == 0 {
		panic(types.ErrInvalidAmount)
	}
	assetOut, okS := fp.MulDivDown(grossOut, fp.BpsScale-cfg.SpreadBps, fp.BpsScale)
	if !okS || assetOut == 0 {
		panic(types.ErrZeroAssets)
	}
	if assetOut < minAssetOut {
		panic(types.ErrSlippageExceeded)
	}

	caller := cur.Previous().Address()
	tok := grc20reg.MustGet(ausd.RegistryKey)
	pre := tok.BalanceOf(selfAddr)
	grc20reg.TransferFrom(0, cur, ausd.RegistryKey, caller, selfAddr, mustInt64(ausdIn))
	post := tok.BalanceOf(selfAddr)
	if post < pre || uint64(post-pre) != ausdIn {
		panic(types.ErrInvalidAmount)
	}
	nextAusd, okA := fp.AddU64(expectedAusd, ausdIn)
	if !okA {
		panic(types.ErrInvalidAmount)
	}
	expectedAusd = nextAusd
	pushAssetTo(cur, cfg, caller, assetOut)

	chain.Emit("SwapDeskAusdToAsset", "caller", caller.String(), "asset_id", assetID, "ausd_in", strconv.FormatUint(ausdIn, 10), "asset_out", strconv.FormatUint(assetOut, 10))
	return assetOut
}

// SwapAssetToAusd converts collateral asset -> aUSD at verified oracle price minus spreadBps.
// Restricted strictly to whitelisted protocol callers (e.g. router_v3, adp_astrolock_v2).
func SwapAssetToAusd(cur realm, assetID string, assetIn, minAusdOut uint64, packedObs string) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAuthorizedCaller(cur)
	if paused {
		panic(types.ErrPaused)
	}
	if assetIn == 0 {
		panic(types.ErrInvalidAmount)
	}
	cfg := mustGetEnabledAsset(assetID)
	if cfg.Kind != types.AssetNativeUgnot {
		rejectUnexpectedSend(cur)
	}

	assetUSD8, ausdUSD8 := resolveVerifiedPrices(cur, cfg, packedObs, false)
	grossAusd, ok := math.CollateralValueInLoan(assetIn, assetUSD8, ausdUSD8, cfg.Decimals, 6)
	if !ok || grossAusd == 0 {
		panic(types.ErrInvalidAmount)
	}
	ausdOut, okS := fp.MulDivDown(grossAusd, fp.BpsScale-cfg.SpreadBps, fp.BpsScale)
	if !okS || ausdOut == 0 {
		panic(types.ErrZeroAssets)
	}
	if ausdOut < minAusdOut {
		panic(types.ErrSlippageExceeded)
	}
	if cfg.MaxSwapAusd > 0 && ausdOut > cfg.MaxSwapAusd {
		panic(types.ErrBorrowCapExceeded)
	}
	checkAndRecordEpochVolume(cfg, ausdOut)
	if ausdOut > expectedAusd {
		panic(types.ErrInsufficientLiq)
	}

	caller := cur.Previous().Address()
	pullAssetFrom(cur, cfg, caller, assetIn)
	expectedAusd -= ausdOut
	grc20reg.Transfer(0, cur, ausd.RegistryKey, caller, mustInt64(ausdOut))

	chain.Emit("SwapDeskAssetToAusd", "caller", caller.String(), "asset_id", assetID, "asset_in", strconv.FormatUint(assetIn, 10), "ausd_out", strconv.FormatUint(ausdOut, 10))
	return ausdOut
}

// ---------------------------------------------------------------- Read-Only Quotes, Invariants & JSON

func QuoteAusdToAsset(assetID string, ausdIn uint64) (uint64, bool) {
	cfg := getAsset(assetID)
	if cfg == nil || !cfg.Enabled || ausdIn == 0 {
		return 0, false
	}
	assetUSD8, ausdUSD8, stale := resolveReadOnlyPrices(cfg, true)
	if stale || assetUSD8 == 0 || ausdUSD8 == 0 {
		return 0, false
	}
	grossOut, ok := math.CollateralValueInLoan(ausdIn, ausdUSD8, assetUSD8, 6, cfg.Decimals)
	if !ok {
		return 0, false
	}
	out, okS := fp.MulDivDown(grossOut, fp.BpsScale-cfg.SpreadBps, fp.BpsScale)
	return out, okS && out > 0
}

func QuoteAssetToAusd(assetID string, assetIn uint64) (uint64, bool) {
	cfg := getAsset(assetID)
	if cfg == nil || !cfg.Enabled || assetIn == 0 {
		return 0, false
	}
	assetUSD8, ausdUSD8, stale := resolveReadOnlyPrices(cfg, false)
	if stale || assetUSD8 == 0 || ausdUSD8 == 0 {
		return 0, false
	}
	grossOut, ok := math.CollateralValueInLoan(assetIn, assetUSD8, ausdUSD8, cfg.Decimals, 6)
	if !ok {
		return 0, false
	}
	out, okS := fp.MulDivDown(grossOut, fp.BpsScale-cfg.SpreadBps, fp.BpsScale)
	return out, okS && out > 0
}

func CheckInvariants() error {
	if reentrancyDepth != 0 {
		return errors.New("swap_desk_v3 invariant: non-zero reentrancyDepth")
	}
	tok := grc20reg.Get(ausd.RegistryKey)
	if tok == nil || uint64(tok.BalanceOf(selfAddr)) < expectedAusd {
		return errors.New("swap_desk_v3 invariant: physical aUSD < expectedAusd")
	}
	ro := banker.NewReadonlyBanker()
	ugBal := ro.GetCoins(selfAddr).AmountOf("ugnot")
	if ugBal < 0 || uint64(ugBal) < expectedUgnot {
		return errors.New("swap_desk_v3 invariant: physical ugnot < expectedUgnot")
	}
	for _, id := range assetOrder {
		cfg := getAsset(id)
		if cfg == nil {
			continue
		}
		need := getInv(id)
		switch cfg.Kind {
		case types.AssetGRC20:
			t := grc20reg.MustGet(cfg.TokenKey)
			if uint64(t.BalanceOf(selfAddr)) < need {
				return errors.New("swap_desk_v3 invariant: physical GRC20 < expected for " + id)
			}
		case types.AssetCustomAdapter:
			if isSeniorPerpKey(cfg.TokenKey) {
				if uint64(lp_vault.SeniorBalanceOf(selfAddr)) < need {
					return errors.New("swap_desk_v3 invariant: physical sALP < expected")
				}
				if lp_vault.SeniorLastDepositTime(selfAddr) != 0 {
					return errors.New("swap_desk_v3 invariant: sALP cooldown accrued on swap desk")
				}
			} else {
				if uint64(lp_vault.BalanceOf(selfAddr)) < need {
					return errors.New("swap_desk_v3 invariant: physical ALP < expected")
				}
				if lp_vault.LastDepositTime(selfAddr) != 0 {
					return errors.New("swap_desk_v3 invariant: ALP cooldown accrued on swap desk")
				}
			}
		}
	}
	return nil
}

// LOW-03: recover unsolicited native ugnot or GRC-20 coins above tracked inventory.
func SweepSurplusUgnot(cur realm, to address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	ro := banker.NewReadonlyBanker()
	bal := ro.GetCoins(selfAddr).AmountOf("ugnot")
	if bal <= 0 || uint64(bal) <= expectedUgnot {
		return 0
	}
	surplus := uint64(bal) - expectedUgnot
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(selfAddr, to, chain.Coins{{Denom: "ugnot", Amount: mustInt64(surplus)}})
	return surplus
}

func SweepSurplusGRC20(cur realm, tokenKey, assetID string, to address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if tokenKey == "" || !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	var tracked uint64
	if tokenKey == ausd.RegistryKey {
		tracked = expectedAusd
	} else if assetID != "" {
		tracked = getInv(assetID)
	} else {
		panic(types.ErrInvalidConfig)
	}
	tok := grc20reg.MustGet(tokenKey)
	bal := tok.BalanceOf(selfAddr)
	if bal <= 0 || uint64(bal) <= tracked {
		return 0
	}
	surplus := uint64(bal) - tracked
	grc20reg.Transfer(0, cur, tokenKey, to, mustInt64(surplus))
	return surplus
}

func CheckInvariantsJSON() string {
	if err := CheckInvariants(); err != nil {
		return `{"ok":false,"error":` + strconv.Quote(err.Error()) + `}`
	}
	return `{"ok":true,"error":""}`
}

func ExportSwapDeskJSON() string {
	var b strings.Builder
	b.WriteString(`{"paused":` + strconv.FormatBool(paused) +
		`,"address":` + strconv.Quote(selfAddr.String()) +
		`,"ausd_inventory":` + strconv.FormatUint(expectedAusd, 10) +
		`,"ugnot_inventory":` + strconv.FormatUint(expectedUgnot, 10) +
		`,"assets":[`)
	for i, id := range assetOrder {
		if i > 0 {
			b.WriteByte(',')
		}
		cfg := getAsset(id)
		inv := expectedUgnot
		if cfg.Kind != types.AssetNativeUgnot {
			inv = getInv(id)
		}
		b.WriteString(`{"asset_id":` + strconv.Quote(cfg.AssetID) +
			`,"kind":` + strconv.Itoa(int(cfg.Kind)) +
			`,"feed_id":` + strconv.Quote(cfg.FeedID) +
			`,"oracle_source":` + strconv.Quote(cfg.OracleSource) +
			`,"spread_bps":` + strconv.FormatUint(cfg.SpreadBps, 10) +
			`,"inventory":` + strconv.FormatUint(inv, 10) +
			`,"enabled":` + strconv.FormatBool(cfg.Enabled) + `}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# AstroLend Swap Desk (`swap_desk_v2`)\n\n")
	b.WriteString("- `aUSD` Inventory: `" + strconv.FormatUint(expectedAusd, 10) + "`\n")
	b.WriteString("- `ugnot` Inventory: `" + strconv.FormatUint(expectedUgnot, 10) + "`\n")
	return b.String()
}
