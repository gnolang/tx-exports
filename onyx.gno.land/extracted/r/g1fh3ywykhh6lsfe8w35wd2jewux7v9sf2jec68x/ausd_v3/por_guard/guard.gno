// Package por_guard enforces Astro Proof-of-Reserve (por_v2) bridge solvency
// and the PSM stablecoin depeg circuit breaker for the aUSD protocol.
//
// Critical semantic rule (TECHNICAL_SPEC §3.3):
//
//	por_v2.AssertMintAllowed(reserveID, mintAmountScaled) adds mintAmountScaled
//	to latest.LiabilitiesScaled to check backing of newly minted bridge tokens.
//	Because aUSD's cdp_engine and psm only accept already-bridged tokens on
//	Gno.land without minting new bridge liabilities, por_guard ALWAYS passes
//	mintAmountScaled = 0 to check the five core bridge-health invariants:
//	  1. Reserve configured
//	  2. !ManualPaused
//	  3. !AutoPaused (circuit breaker on BackingRatioBps < MinBackingBps)
//	  4. Latest PoR attestation fresh (now - Timestamp <= MaxAgeSec)
//	  5. latest.BackingRatioBps >= MinBackingBps (and within bridge mint cap)
package por_guard

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/por_v2"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/oracle_adapter"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	// DefaultMinPSMUsd8 is the default stablecoin depeg guard floor ($0.985 at 1e8 scale).
	DefaultMinPSMUsd8 uint64 = 98_500_000
)

// GuardError wraps an aUSD sentinel error (ErrBridgeUnhealthy or
// ErrStablecoinDepegged) with a machine-readable reason; match via errors.Is.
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

// Unwrap exposes the sentinel error for errors.Is.
func (e *GuardError) Unwrap() error { return e.Base }

// IsBridgeHealthy checks all five PoR v2 bridge-health conditions via
// por_v2.AssertMintAllowed(reserveID, 0) and returns (ok, reason).
func IsBridgeHealthy(reserveID string) (bool, string) {
	return por_v2.AssertMintAllowed(reserveID, 0)
}

// BridgeStatus is a non-panicking alias for IsBridgeHealthy, returning
// (healthy, reason) from por_v2.AssertMintAllowed(reserveID, 0).
func BridgeStatus(reserveID string) (bool, string) {
	return IsBridgeHealthy(reserveID)
}

// IsBridgeUndercollateralized reports true ONLY when por_v2 attests actual
// backing insolvency ("undercollateralized_circuit_breaker" or
// "backing_below_minimum_bps"), returning false for healthy reserves and
// transient liveness/maintenance states ("attestation_expired",
// "manual_pause_active", "no_reserve_attestation", "reserve_not_configured").
func IsBridgeUndercollateralized(reserveID string) (bool, string) {
	ok, reason := por_v2.AssertMintAllowed(reserveID, 0)
	if ok {
		return false, reason
	}
	if reason == "undercollateralized_circuit_breaker" || reason == "backing_below_minimum_bps" {
		return true, reason
	}
	return false, reason
}

// AssertBridgeHealthy verifies that reserveID passes por_v2.AssertMintAllowed(reserveID, 0)
// and panics with a wrapped types.ErrBridgeUnhealthy (carrying the por_v2 reason) if not.
func AssertBridgeHealthy(reserveID string) {
	ok, reason := por_v2.AssertMintAllowed(reserveID, 0)
	if !ok {
		panic(&GuardError{
			Base:   types.ErrBridgeUnhealthy,
			Reason: reserveID + ": " + reason,
		})
	}
}

func extractJSONUintField(obj, key string) (uint64, bool) {
	needle := `"` + key + `":`
	idx := strings.Index(obj, needle)
	if idx < 0 {
		return 0, false
	}
	s := obj[idx+len(needle):]
	end := 0
	for end < len(s) && s[end] >= '0' && s[end] <= '9' {
		end++
	}
	if end == 0 {
		return 0, false
	}
	v, err := strconv.ParseUint(s[:end], 10, 64)
	if err != nil {
		return 0, false
	}
	return v, true
}

// parsePoRReserveSnapshot parses reserves_scaled, decimals, and min_backing_bps for reserveID
// from por_v2.ExportPoRJSON() without introducing any dependency changes on por_v2.
func parsePoRReserveSnapshot(rawJSON, reserveID string) (reservesScaled uint64, decimals uint8, minBackingBps uint64, ok bool) {
	needle := `"reserve_id":"` + reserveID + `"`
	idx := strings.Index(rawJSON, needle)
	if idx < 0 {
		return 0, 0, 0, false
	}
	tail := rawJSON[idx:]
	endObj := strings.Index(tail, "}")
	if endObj < 0 {
		return 0, 0, 0, false
	}
	obj := tail[:endObj+1]
	res, okR := extractJSONUintField(obj, "reserves_scaled")
	dec, okD := extractJSONUintField(obj, "decimals")
	minBps, okM := extractJSONUintField(obj, "min_backing_bps")
	if !okR || !okD || !okM || dec > uint64(types.MaxCollateralDecimals) {
		return 0, 0, 0, false
	}
	return res, uint8(dec), minBps, true
}

// IsBridgeHealthyWithSupply enforces all five por_v2 bridge checks PLUS a same-block
// live GRC-20 TotalSupply <= attested reserves backing check (ECON-04), catching infinite
// bridge mints on Gno.land immediately in Block N before the next off-chain attestation.
func IsBridgeHealthyWithSupply(reserveID, tokenRegKey string) (bool, string) {
	ok, reason := por_v2.AssertMintAllowed(reserveID, 0)
	if !ok {
		return false, reason
	}
	if tokenRegKey == "" {
		return true, "ok"
	}
	tok := grc20reg.Get(tokenRegKey)
	if tok == nil {
		return false, "token_not_registered"
	}
	rawSup := tok.TotalSupply()
	if rawSup < 0 {
		return false, "invalid_token_supply"
	}
	reservesScaled, porDec, minBackingBps, okSnap := parsePoRReserveSnapshot(por_v2.ExportPoRJSON(), reserveID)
	if !okSnap {
		return false, "por_snapshot_unavailable"
	}
	tokDec := tok.GetDecimals()
	if tokDec < 0 || tokDec > int(types.MaxCollateralDecimals) {
		return false, "invalid_token_decimals"
	}
	liveSupScaled, okScale := fp.NormalizeToScale(uint64(rawSup), uint8(tokDec), porDec, true)
	if !okScale {
		return false, "supply_scale_overflow"
	}
	if liveSupScaled == 0 {
		return true, "ok"
	}
	backingBps, okDiv := fp.MulDiv64Floor(reservesScaled, fp.BpsScale, liveSupScaled)
	if !okDiv || backingBps < minBackingBps {
		return false, "live_supply_exceeds_por_reserves"
	}
	return true, "ok"
}

// AssertBridgeHealthyWithSupply panics ErrBridgeUnhealthy if PoR or same-block live supply fails.
func AssertBridgeHealthyWithSupply(reserveID, tokenRegKey string) {
	ok, reason := IsBridgeHealthyWithSupply(reserveID, tokenRegKey)
	if !ok {
		panic(&GuardError{
			Base:   types.ErrBridgeUnhealthy,
			Reason: reserveID + ": " + reason,
		})
	}
}

// CheckPSMCollateralPrice verifies the PSM stablecoin's USD price (1e8) via
// oracle_adapter.VerifyLatestOrNewer and enforces the depeg floor minUsd8
// (defaulting to DefaultMinPSMUsd8 = 98_500_000 = $0.985 when minUsd8 == 0).
//
// When pd.Price < minUsd8 it emits PSMDepegGuardTripped and panics with a
// wrapped types.ErrStablecoinDepegged so SwapInToAUSD aborts immediately.
// Returns the verified 8-decimal price when pd.Price >= minUsd8.
func CheckPSMCollateralPrice(cur realm, feedID, packedObs string, minUsd8 uint64) uint64 {
	if minUsd8 == 0 {
		minUsd8 = DefaultMinPSMUsd8
	}
	if minUsd8 > fp.PriceScale {
		panic(types.ErrInvalidConfig)
	}
	pd := oracle_adapter.VerifyLatestOrNewer(cross(cur), feedID, packedObs, 0)
	if pd.Price < minUsd8 {
		chain.Emit(
			"PSMDepegGuardTripped",
			"feed_id", feedID,
			"price_usd8", strconv.FormatUint(pd.Price, 10),
			"min_usd8", strconv.FormatUint(minUsd8, 10),
		)
		panic(&GuardError{
			Base:   types.ErrStablecoinDepegged,
			Reason: feedID + ": price=" + strconv.FormatUint(pd.Price, 10) + " min=" + strconv.FormatUint(minUsd8, 10),
		})
	}
	return pd.Price
}

// Render displays the aUSD PoR & PSM Depeg Guard status and delegates the
// live reserve table to por_v2.Render. Passing a reserveID as path prints an
// explicit health verdict for that reserve.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# aUSD PoR & Depeg Guard\n\n")
	b.WriteString("- **Bridge Health Rule:** `por_v2.AssertMintAllowed(reserveID, 0)`\n")
	b.WriteString("- **Default PSM Depeg Floor:** $" + types_v2.FormatFixed(DefaultMinPSMUsd8, types.PriceDecimals) +
		" (`" + strconv.FormatUint(DefaultMinPSMUsd8, 10) + "`)\n")
	if id := strings.TrimSpace(path); id != "" {
		ok, reason := IsBridgeHealthy(id)
		status := "HEALTHY"
		if !ok {
			status = "UNHEALTHY (" + reason + ")"
		}
		b.WriteString("- **Reserve `" + id + "`:** " + status + "\n")
	}
	b.WriteString("\n")
	b.WriteString(por_v2.Render(""))
	return b.String()
}
