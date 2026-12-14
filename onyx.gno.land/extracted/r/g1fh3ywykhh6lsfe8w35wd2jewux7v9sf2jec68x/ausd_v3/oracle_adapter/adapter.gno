// Package oracle_adapter is the hardened aUSD wrapper around AstroOracle v2
// (gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/oracle_v2).
//
// It ports AstroPerp's oracle_adapter hardening (GNO-C4, GNO-M8b) and closes
// GNO-L6:
//
//   - GNO-L6: every price consumed by aUSD MUST have Decimals == 8
//     (types.ErrInvalidDecimals) and Price > 0 (types.ErrInvalidPrice).
//   - GNO-C4: VerifyLatestOrNewer rejects ticks older than the latest committed
//     round, and when oracle_v2 answers with a stateless RoundID == 0 tick
//     (same-tick replay branch, which skips oracle_v2's own circuit breaker)
//     or on VerifyStateless, the adapter enforces the deviation guard against
//     GetLatestPrice using oracle_v2.EffectiveMaxDeviationBps (or the per-feed
//     MaxDevOverrideBps).
//   - GNO-M8b: optional ring-buffer TWAP cross-check ignores sparse-window
//     errors (ErrInsufficientSamples, ErrNoPriceData, ringbuf_v2.ErrNoWindowSamples).
//   - Freshness: the effective max age is min(requested, policy, feed
//     MaxPublishAgeSec), so callers can only tighten, never loosen, staleness.
//   - Optional external (GnoSwap CLMM) TWAP cross-check via BindExternalTWAP.
//   - Oracle Safe Mode: IsSafeMode / AssertDebtExpansionAllowed lock debt
//     expansion when the oracle (or adapter) is paused or the latest committed
//     round is older than SafeModeStaleSec, while LastGoodPrice keeps repay /
//     add-collateral / full-close paths usable.
//
// Price-safety panics wrap an aUSD sentinel from gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/types;
// match with errors.Is (e.g. errors.Is(err, types.ErrStalePrice)).
package oracle_adapter

import (
	"chain"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/ringbuf_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/verifier_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/oracle_v2"
)

const (
	// DefaultInitialAdmin is used when the realm is deployed without a valid caller.
	DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	// DefaultMaxAgeSec is the per-tick freshness bound for feeds without a policy.
	DefaultMaxAgeSec int64 = 60
	// DefaultSafeModeStaleSec: a feed whose latest committed round is older than
	// this enters Oracle Safe Mode (debt expansion disabled).
	DefaultSafeModeStaleSec int64 = 3_600
)

// Adapter-local errors (governance / deviation / TWAP guards). Price-safety
// failures use the aUSD sentinels from gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/types.
var (
	ErrNoPendingAdmin    = errors.New("oracle_adapter: no pending admin")
	ErrInvalidAddress    = errors.New("oracle_adapter: invalid address")
	ErrDeviationGuard    = errors.New("oracle_adapter: tick exceeds deviation guard")
	ErrRingTWAPGuard     = errors.New("oracle_adapter: price diverges from ring-buffer TWAP")
	ErrExternalTWAPGuard = errors.New("oracle_adapter: price diverges from external TWAP")
)

// GuardError wraps an aUSD sentinel error with a machine-readable reason.
type GuardError struct {
	Base   error
	Reason string
}

// Error implements error.
func (e *GuardError) Error() string {
	if e.Reason == "" {
		return e.Base.Error()
	}
	return e.Base.Error() + ": " + e.Reason
}

// Unwrap exposes the sentinel for errors.Is.
func (e *GuardError) Unwrap() error { return e.Base }

func fail(base error, reason string) {
	panic(&GuardError{Base: base, Reason: reason})
}

// TWAPReader matches gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/gnoswap_twap.Adapter (and oracle_v2.TWAPSource).
type TWAPReader interface {
	GetTWAP(feedID string, windowSec int64) (uint64, bool)
}

// FeedPolicy holds per-feed safety overrides enforced by the adapter.
type FeedPolicy struct {
	FeedID             string
	MaxAgeSec          int64  // per-tick freshness bound (clamped by feed MaxPublishAgeSec)
	MaxDevOverrideBps  uint64 // 0 = inherit oracle_v2.EffectiveMaxDeviationBps
	SafeModeStaleSec   int64  // latest-round age that triggers Oracle Safe Mode
	EnableRingTWAP     bool
	RingTWAPWindowSec  int64
	RingTWAPMinSamples int
	MaxRingTWAPDevBps  uint64
}

type externalTWAPBinding struct {
	reader    TWAPReader
	windowSec int64
	maxDevBps uint64
}

var (
	admin        address
	pendingAdmin address
	guardian     address
	paused       bool
	policies     avl.Tree // feedID -> FeedPolicy
	extTWAPs     avl.Tree // feedID -> externalTWAPBinding
)

func init(cur realm) {
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	guardian = deployer
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

// ---------------------------------------------------------------- governance

// ProposeAdmin starts a two-step admin handover (admin only).
func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() {
		panic(ErrInvalidAddress)
	}
	pendingAdmin = candidate
	chain.Emit("AdminProposed", "current", admin.String(), "pending", candidate.String())
}

// AcceptAdmin completes the handover; must be called by the pending admin.
func AcceptAdmin(cur realm) {
	if pendingAdmin == "" {
		panic(ErrNoPendingAdmin)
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

// CancelPendingAdmin clears an open handover proposal (admin only).
func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = ""
	chain.Emit("AdminProposalCancelled", "by", admin.String())
}

// SetGuardian sets the emergency-pause guardian (admin only).
func SetGuardian(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic(ErrInvalidAddress)
	}
	guardian = addr
	chain.Emit("GuardianUpdated", "guardian", addr.String())
}

// EmergencyPause forces Oracle Safe Mode on every feed (admin or guardian).
func EmergencyPause(cur realm) {
	caller := cur.Previous().Address()
	if caller != admin && caller != guardian {
		panic(types.ErrUnauthorized)
	}
	paused = true
	chain.Emit("AdapterPaused", "by", caller.String())
}

// SetPaused pauses or unpauses the adapter (admin only).
func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	paused = p
	chain.Emit("AdapterPauseSet", "paused", strconv.FormatBool(p))
}

// ConfigureFeed stores the per-feed freshness, deviation override, and Safe Mode
// staleness threshold (admin only), preserving any existing ring-TWAP settings.
// maxAgeSec > 0, maxDevOverrideBps <= oracle_v2.MaxDeviationHardCapBps (0 = inherit),
// safeModeStaleSec >= maxAgeSec (0 = DefaultSafeModeStaleSec).
func ConfigureFeed(cur realm, feedID string, maxAgeSec int64, maxDevOverrideBps uint64, safeModeStaleSec int64) {
	assertAdmin(cur)
	if safeModeStaleSec == 0 {
		safeModeStaleSec = DefaultSafeModeStaleSec
	}
	if strings.TrimSpace(feedID) == "" || len(feedID) > oracle_v2.MaxFeedIDLen || maxAgeSec <= 0 ||
		maxDevOverrideBps > oracle_v2.MaxDeviationHardCapBps || safeModeStaleSec < maxAgeSec {
		panic(types.ErrInvalidConfig)
	}
	pol := getPolicy(feedID)
	pol.FeedID = feedID
	pol.MaxAgeSec = maxAgeSec
	pol.MaxDevOverrideBps = maxDevOverrideBps
	pol.SafeModeStaleSec = safeModeStaleSec
	policies.Set(feedID, pol)
	chain.Emit("FeedPolicyConfigured",
		"feed_id", feedID,
		"max_age_sec", strconv.FormatInt(maxAgeSec, 10),
		"max_dev_override_bps", strconv.FormatUint(maxDevOverrideBps, 10),
		"safe_mode_stale_sec", strconv.FormatInt(safeModeStaleSec, 10))
}

// ConfigureRingTWAP enables or disables the oracle_v2 ring-buffer TWAP guard
// (with GNO-M8b sparse-window tolerance) for feedID (admin only).
func ConfigureRingTWAP(cur realm, feedID string, enabled bool, windowSec int64, minSamples int, maxDevBps uint64) {
	assertAdmin(cur)
	if strings.TrimSpace(feedID) == "" || len(feedID) > oracle_v2.MaxFeedIDLen {
		panic(types.ErrInvalidConfig)
	}
	if enabled && (windowSec <= 0 || minSamples < 1 || maxDevBps == 0 || maxDevBps > types_v2.MaxBps) {
		panic(types.ErrInvalidConfig)
	}
	pol := getPolicy(feedID)
	pol.FeedID = feedID
	pol.EnableRingTWAP = enabled
	pol.RingTWAPWindowSec = windowSec
	pol.RingTWAPMinSamples = minSamples
	pol.MaxRingTWAPDevBps = maxDevBps
	policies.Set(feedID, pol)
	chain.Emit("RingTWAPConfigured",
		"feed_id", feedID,
		"enabled", strconv.FormatBool(enabled),
		"window_sec", strconv.FormatInt(windowSec, 10),
		"max_dev_bps", strconv.FormatUint(maxDevBps, 10))
}

// BindExternalTWAP binds a GnoSwap CLMM (gnoswap_twap.Adapter) or compatible
// TWAP cross-check to feedID (admin only). Ticks deviating more than maxDevBps
// from a valid external TWAP are rejected.
func BindExternalTWAP(cur realm, feedID string, reader TWAPReader, windowSec int64, maxDevBps uint64) {
	assertAdmin(cur)
	if strings.TrimSpace(feedID) == "" || len(feedID) > oracle_v2.MaxFeedIDLen ||
		reader == nil || windowSec <= 0 || maxDevBps == 0 || maxDevBps > types_v2.MaxBps {
		panic(types.ErrInvalidConfig)
	}
	extTWAPs.Set(feedID, externalTWAPBinding{reader: reader, windowSec: windowSec, maxDevBps: maxDevBps})
	chain.Emit("ExternalTWAPBound",
		"feed_id", feedID,
		"window_sec", strconv.FormatInt(windowSec, 10),
		"max_dev_bps", strconv.FormatUint(maxDevBps, 10))
}

// ClearExternalTWAP removes the external TWAP binding of feedID (admin only).
func ClearExternalTWAP(cur realm, feedID string) {
	assertAdmin(cur)
	extTWAPs.Remove(feedID)
	chain.Emit("ExternalTWAPCleared", "feed_id", feedID)
}

// ---------------------------------------------------------------- internals

func getPolicy(feedID string) FeedPolicy {
	if v := policies.Get(feedID); v != nil {
		return v.(FeedPolicy)
	}
	return FeedPolicy{FeedID: feedID, MaxAgeSec: DefaultMaxAgeSec, SafeModeStaleSec: DefaultSafeModeStaleSec}
}

func resolveMaxAge(pol FeedPolicy, requested int64, cfg types_v2.FeedConfig) int64 {
	age := pol.MaxAgeSec
	if age <= 0 {
		age = DefaultMaxAgeSec
	}
	if requested > 0 && requested < age {
		age = requested
	}
	if cfg.MaxPublishAgeSec > 0 && age > cfg.MaxPublishAgeSec {
		age = cfg.MaxPublishAgeSec
	}
	return age
}

// mapOracleErr converts oracle_v2 / verifier_v2 / types_v2 failures into aUSD sentinels.
func mapOracleErr(err error) {
	switch err {
	case oracle_v2.ErrPaused:
		fail(types.ErrOracleSafeMode, "oracle_paused")
	case oracle_v2.ErrFeedPaused:
		fail(types.ErrOracleSafeMode, "feed_paused")
	case oracle_v2.ErrStalePrice, verifier_v2.ErrStaleObservation:
		fail(types.ErrStalePrice, err.Error())
	case oracle_v2.ErrNoPriceData, verifier_v2.ErrInvalidPrice, types_v2.ErrInvalidPackedData:
		fail(types.ErrInvalidPrice, err.Error())
	}
	panic(err)
}

// validatePriceData enforces the GNO-L6 hard checks.
func validatePriceData(pd types_v2.PriceData) error {
	if pd.Decimals != types.PriceDecimals {
		return types.ErrInvalidDecimals
	}
	if pd.Price == 0 {
		return types.ErrInvalidPrice
	}
	return nil
}

func mustValid(pd types_v2.PriceData) {
	if err := validatePriceData(pd); err != nil {
		fail(err, pd.FeedID)
	}
}

func effectiveDeviation(pol FeedPolicy, feedID string, now int64) uint64 {
	if pol.MaxDevOverrideBps > 0 {
		return pol.MaxDevOverrideBps
	}
	eff, err := oracle_v2.EffectiveMaxDeviationBps(feedID, now)
	if err != nil {
		panic(err)
	}
	return eff
}

func checkRingTWAP(pol FeedPolicy, feedID string, effAge int64, price uint64) {
	if !pol.EnableRingTWAP || pol.MaxRingTWAPDevBps == 0 {
		return
	}
	twap, err := oracle_v2.GetTWAPStrict(feedID, pol.RingTWAPWindowSec, effAge, pol.RingTWAPMinSamples)
	if err == nil && twap > 0 {
		if types_v2.DeviationBps(twap, price) > pol.MaxRingTWAPDevBps {
			panic(ErrRingTWAPGuard)
		}
		return
	}
	// GNO-M8b: ignore sparse ring-buffer window errors so fresh feeds / post-gap recoveries don't brick.
	if err != nil &&
		err != oracle_v2.ErrInsufficientSamples &&
		err != oracle_v2.ErrNoPriceData &&
		err != ringbuf_v2.ErrNoWindowSamples {
		mapOracleErr(err)
	}
}

func checkExternalTWAP(feedID string, price uint64) {
	v := extTWAPs.Get(feedID)
	if v == nil {
		return
	}
	b := v.(externalTWAPBinding)
	if twap, ok := b.reader.GetTWAP(feedID, b.windowSec); ok && twap > 0 {
		if types_v2.DeviationBps(twap, price) > b.maxDevBps {
			panic(ErrExternalTWAPGuard)
		}
	}
}

// ---------------------------------------------------------------- price API

// VerifyLatestOrNewer returns a hardened 8-decimal price for feedID.
//
// With packedObs != "" it calls oracle_v2.VerifyAndUpdateIfNewer (pull oracle,
// safe for many same-block TXs) with minTs = latest committed timestamp, so a
// tick older than the latest round is rejected; RoundID == 0 answers are
// re-checked against GetLatestPrice with the effective deviation cap (GNO-C4),
// and any tighter MaxDevOverrideBps is also enforced on committed rounds.
// With packedObs == "" it reads the latest committed round with the same
// staleness bound (oracle_v2.GetPriceStrict).
// maxAgeSec <= 0 uses the feed policy; callers can only tighten the bound.
func VerifyLatestOrNewer(cur realm, feedID, packedObs string, maxAgeSec int64) types_v2.PriceData {
	if paused {
		fail(types.ErrOracleSafeMode, "adapter_paused")
	}
	cfg, err := oracle_v2.GetFeedConfig(feedID)
	if err != nil {
		panic(err)
	}
	if cfg.Decimals != types.PriceDecimals {
		fail(types.ErrInvalidDecimals, feedID)
	}
	pol := getPolicy(feedID)
	effAge := resolveMaxAge(pol, maxAgeSec, cfg)
	now := time.Now().Unix()

	if strings.TrimSpace(packedObs) == "" {
		pd, err := oracle_v2.GetPriceStrict(feedID, effAge)
		if err != nil {
			mapOracleErr(err)
		}
		mustValid(pd)
		checkRingTWAP(pol, feedID, effAge, pd.Price)
		checkExternalTWAP(feedID, pd.Price)
		return pd
	}

	latest, latestErr := oracle_v2.GetLatestPrice(feedID)
	hasLatest := latestErr == nil && latest.Price > 0
	var minTs int64
	if hasLatest {
		minTs = latest.Timestamp
	}

	pd, err := oracle_v2.VerifyAndUpdateIfNewer(cross(cur), feedID, packedObs, minTs, effAge)
	if err != nil {
		mapOracleErr(err)
	}
	mustValid(pd)
	if now-pd.Timestamp > effAge {
		fail(types.ErrStalePrice, "tick_older_than_max_age")
	}
	if hasLatest && pd.Timestamp < latest.Timestamp {
		fail(types.ErrStalePrice, "tick_older_than_latest_round")
	}
	// GNO-C4: oracle_v2 skips its circuit breaker on the RoundID == 0 replay branch;
	// also enforce any tighter adapter MaxDevOverrideBps even when a new round commits.
	if hasLatest && (pd.RoundID == 0 || pol.MaxDevOverrideBps > 0) {
		effDev := effectiveDeviation(pol, feedID, now)
		if effDev > 0 && types_v2.DeviationBps(latest.Price, pd.Price) > effDev {
			panic(ErrDeviationGuard)
		}
	}
	checkRingTWAP(pol, feedID, effAge, pd.Price)
	checkExternalTWAP(feedID, pd.Price)
	return pd
}

// VerifyStateless verifies packedObs against oracle_v2 without mutating oracle
// storage, enforcing Decimals == 8, Price > 0, freshness, deviation vs latest,
// ring-TWAP (GNO-M8b), and external TWAP.
func VerifyStateless(feedID, packedObs string, maxAgeSec int64) types_v2.PriceData {
	if paused {
		fail(types.ErrOracleSafeMode, "adapter_paused")
	}
	if strings.TrimSpace(packedObs) == "" {
		fail(types.ErrInvalidPrice, "empty_packed_observations")
	}
	cfg, err := oracle_v2.GetFeedConfig(feedID)
	if err != nil {
		panic(err)
	}
	if cfg.Decimals != types.PriceDecimals {
		fail(types.ErrInvalidDecimals, feedID)
	}
	pol := getPolicy(feedID)
	effAge := resolveMaxAge(pol, maxAgeSec, cfg)
	now := time.Now().Unix()

	pd, err := oracle_v2.VerifyPricePacked(feedID, packedObs)
	if err != nil {
		mapOracleErr(err)
	}
	mustValid(pd)
	if now-pd.Timestamp > effAge {
		fail(types.ErrStalePrice, "tick_older_than_max_age")
	}
	if latest, err := oracle_v2.GetLatestPrice(feedID); err == nil && latest.Price > 0 {
		effDev := effectiveDeviation(pol, feedID, now)
		if effDev > 0 && types_v2.DeviationBps(latest.Price, pd.Price) > effDev {
			panic(ErrDeviationGuard)
		}
	}
	checkRingTWAP(pol, feedID, effAge, pd.Price)
	checkExternalTWAP(feedID, pd.Price)
	return pd
}

// SafeModeStatus reports whether feedID is in Oracle Safe Mode and why
// ("ok", "adapter_paused", "oracle_paused", "feed_not_found", "feed_paused",
// "invalid_decimals", "no_price", "stale_price").
func SafeModeStatus(feedID string) (bool, string) {
	if paused {
		return true, "adapter_paused"
	}
	if oracle_v2.IsPaused() {
		return true, "oracle_paused"
	}
	cfg, err := oracle_v2.GetFeedConfig(feedID)
	if err != nil {
		return true, "feed_not_found"
	}
	if cfg.Paused {
		return true, "feed_paused"
	}
	if cfg.Decimals != types.PriceDecimals {
		return true, "invalid_decimals"
	}
	latest, err := oracle_v2.GetLatestPrice(feedID)
	if err != nil || latest.Price == 0 {
		return true, "no_price"
	}
	staleSec := getPolicy(feedID).SafeModeStaleSec
	if staleSec <= 0 {
		staleSec = DefaultSafeModeStaleSec
	}
	if time.Now().Unix()-latest.Timestamp > staleSec {
		return true, "stale_price"
	}
	return false, "ok"
}

// IsSafeMode reports whether debt expansion must be blocked for feedID.
func IsSafeMode(feedID string) bool {
	safe, _ := SafeModeStatus(feedID)
	return safe
}

// AssertDebtExpansionAllowed panics (wrapped types.ErrOracleSafeMode) when
// feedID is in Oracle Safe Mode. cdp_engine / psm call it before OpenVault,
// Mint, WithdrawCollateral and PSM SwapIn (after VerifyLatestOrNewer, so a
// fresh packed tick has already refreshed the latest round).
func AssertDebtExpansionAllowed(feedID string) {
	if safe, reason := SafeModeStatus(feedID); safe {
		fail(types.ErrOracleSafeMode, reason)
	}
}

// LastGoodPrice returns the latest committed 8-decimal round for feedID
// without freshness or pause checks, for repay / add-collateral / close paths
// that must keep working in Oracle Safe Mode. ok is false when no valid
// (Decimals == 8, Price > 0) round exists.
func LastGoodPrice(feedID string) (types_v2.PriceData, bool) {
	pd, err := oracle_v2.GetLatestPrice(feedID)
	if err != nil || validatePriceData(pd) != nil {
		return types_v2.PriceData{}, false
	}
	return pd, true
}

// ---------------------------------------------------------------- getters & render

// Admin returns the adapter admin.
func Admin() address { return admin }

// PendingAdmin returns the pending admin candidate ("" if none).
func PendingAdmin() address { return pendingAdmin }

// Guardian returns the emergency-pause guardian.
func Guardian() address { return guardian }

// IsPaused reports whether the adapter is paused.
func IsPaused() bool { return paused }

// Policy returns the effective policy for feedID (defaults if unconfigured).
func Policy(feedID string) FeedPolicy { return getPolicy(feedID) }

// HasExternalTWAP reports whether feedID has an external TWAP binding.
func HasExternalTWAP(feedID string) bool { return extTWAPs.Has(feedID) }

// Render shows adapter governance and per-feed Safe Mode status.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# aUSD Oracle Adapter\n\n")
	b.WriteString("- **Paused:** " + strconv.FormatBool(paused) + "\n")
	b.WriteString("- **Admin:** `" + admin.String() + "`\n")
	if pendingAdmin != "" {
		b.WriteString("- **Pending Admin:** `" + pendingAdmin.String() + "`\n")
	}
	b.WriteString("- **Guardian:** `" + guardian.String() + "`\n")
	b.WriteString("- **Required Decimals:** 8\n")
	b.WriteString("- **Default Max Age:** " + strconv.FormatInt(DefaultMaxAgeSec, 10) + "s, **Safe Mode Stale:** " +
		strconv.FormatInt(DefaultSafeModeStaleSec, 10) + "s\n\n")
	b.WriteString("| Feed | Max Age | Dev Override | Safe Mode Stale | Ring TWAP | Ext TWAP | Safe Mode | Last Good Price |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n")
	feeds := oracle_v2.ListFeeds()
	if len(feeds) == 0 {
		b.WriteString("| _none_ | - | - | - | - | - | - | - |\n")
		return b.String()
	}
	for _, id := range feeds {
		pol := getPolicy(id)
		safe, reason := SafeModeStatus(id)
		mode := "OFF"
		if safe {
			mode = "ON (" + reason + ")"
		}
		priceStr := "-"
		if pd, ok := LastGoodPrice(id); ok {
			priceStr = "$" + types_v2.FormatFixed(pd.Price, pd.Decimals)
		}
		b.WriteString("| " + id + " | " + strconv.FormatInt(pol.MaxAgeSec, 10) + "s | " +
			strconv.FormatUint(pol.MaxDevOverrideBps, 10) + " bps | " +
			strconv.FormatInt(pol.SafeModeStaleSec, 10) + "s | " +
			strconv.FormatBool(pol.EnableRingTWAP) + " | " +
			strconv.FormatBool(extTWAPs.Has(id)) + " | " + mode + " | " + priceStr + " |\n")
	}
	return b.String()
}
