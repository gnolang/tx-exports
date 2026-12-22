// Package oracle_adapter_v3 bridges AstroLend's immutable core_v1 to AstroOracle v3
// (oracle_v3 + por_v2), verifying single-feed Merkle inclusion proofs (Base64 RawStdEncoding),
// enforcing Decimals == 8, Price > 0, strict FeedID binding (anti cross-feed spoof),
// GNO-C4 stateless replay/deviation guards, fixed-peg + depeg guards for Phase 1 aUSD,
// Oracle Safe Mode, and por_v2 bridge circuit breakers.
package oracle_adapter_v3

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-astro000/astrooracle/types_v2"
	"gno.land/p/nym-astro000/astrolend_beta/fp"
	"gno.land/p/nym-astro000/astrolend_beta/interfaces"
	"gno.land/p/nym-astro000/astrolend_beta/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/nym-astro000/astrooracle/oracle_v3"
	"gno.land/r/nym-astro000/astrooracle/por_v2"
	"gno.land/r/nym-astro000/astrolend_beta/core_v1"
)

const (
	DefaultFallbackAdminPath = "gno.land/r/nym-astro000/astrolend_beta/governance"
	DefaultMaxAgeSec         = int64(60)
	DefaultSafeModeStaleSec  = int64(3_600)
	DefaultMinGuardUSD8      = uint64(98_500_000) // $0.985 depeg guard floor
)

type FeedPolicy struct {
	FeedID           string
	MaxAgeSec        int64
	SafeModeStaleSec int64
	MaxDevOverrideBp uint64
	FixedUSD8        uint64 // > 0 for fixed-peg Phase 1 AUSD/USD (100_000_000)
	DepegGuardFeedID string // optional external feed e.g. "USDC/USD"
	MinDepegGuard8   uint64 // minimum USD8 floor for DepegGuardFeedID
	MaxDepegGuard8   uint64 // optional upper USD8 ceiling for DepegGuardFeedID
	MarketFeedID     string // optional live market feed (e.g. AUSD/USD) to detect independent depeg
	PoRReserveID     string // optional PoR reserve guard for fixed-peg asset
}

type priceAnchor struct {
	Price     uint64
	Timestamp int64
}

type pendingFixedPeg struct {
	FixedUSD8    uint64
	GuardFeedID  string
	MinGuardUSD8 uint64
	ValidAt      int64
}

type astroOracle struct{}

var (
	selfAddr           address
	admin              address
	pendingAdmin       address
	guardian           address
	paused             bool
	timelockSec        int64 = types.DefaultTimelockSec
	policies           avl.Tree // feedID -> *FeedPolicy
	lastAcceptedPrices avl.Tree // feedID -> *priceAnchor (MED-01 local anchor)
	pendingFixedFeeds  avl.Tree // feedID -> *pendingFixedPeg (GOV-H4)
	feedOrder          []string
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = chain.PackageAddress(DefaultFallbackAdminPath)
	}
	admin = deployer
	guardian = deployer
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func assertAdminOrGuardian(cur realm) {
	caller := cur.Previous().Address()
	if caller != admin && caller != guardian {
		panic(types.ErrUnauthorized)
	}
}

func Address() address      { return selfAddr }
func Admin() address        { return admin }
func PendingAdmin() address { return pendingAdmin }
func Guardian() address     { return guardian }

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() || candidate == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = candidate
	chain.Emit("OracleAdapterV3AdminProposed", "admin", admin.String(), "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
	if !pendingAdmin.IsValid() || cur.Previous().Address() != pendingAdmin {
		panic(types.ErrUnauthorized)
	}
	old := admin
	admin = pendingAdmin
	pendingAdmin = address("")
	chain.Emit("OracleAdapterV3AdminAccepted", "old", old.String(), "new", admin.String())
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = address("")
}

func SetGuardian(cur realm, g address) {
	assertAdmin(cur)
	if !g.IsValid() {
		panic(types.ErrInvalidConfig)
	}
	guardian = g
	chain.Emit("OracleAdapterV3GuardianSet", "guardian", g.String())
}

func SetPaused(cur realm, p bool) {
	if !p {
		assertAdmin(cur)
	} else {
		assertAdminOrGuardian(cur)
	}
	paused = p
	chain.Emit("OracleAdapterV3Paused", "paused", strconv.FormatBool(p))
}

func savePolicy(feedID string, pol *FeedPolicy) {
	if !policies.Has(feedID) {
		feedOrder = append(feedOrder, feedID)
	}
	policies.Set(feedID, pol)
}

func ConfigureFeed(cur realm, feedID string, maxAgeSec, safeModeStaleSec int64, maxDevOverrideBp uint64) {
	assertAdmin(cur)
	if feedID == "" || maxAgeSec <= 0 || safeModeStaleSec <= 0 {
		panic(types.ErrInvalidConfig)
	}
	if raw := policies.Get(feedID); raw != nil && raw.(*FeedPolicy).FixedUSD8 > 0 {
		panic(types.ErrInvalidConfig)
	}
	pol := &FeedPolicy{
		FeedID:           feedID,
		MaxAgeSec:        maxAgeSec,
		SafeModeStaleSec: safeModeStaleSec,
		MaxDevOverrideBp: maxDevOverrideBp,
	}
	savePolicy(feedID, pol)
	chain.Emit("OracleV3FeedConfigured", "feed_id", feedID, "max_age", strconv.FormatInt(maxAgeSec, 10), "safe_stale", strconv.FormatInt(safeModeStaleSec, 10))
}

func ConfigureFixedPegFeed(cur realm, feedID string, fixedUSD8 uint64, guardFeedID string, minGuardUSD8 uint64) {
	assertAdmin(cur)
	if feedID == "" || fixedUSD8 == 0 {
		panic(types.ErrInvalidConfig)
	}
	var mktFeed, porRes string
	if raw := policies.Get(feedID); raw != nil {
		existing := raw.(*FeedPolicy)
		// GOV-H4: never convert an existing live oracle feed into a fixed-peg feed.
		if existing.FixedUSD8 == 0 {
			panic(types.ErrInvalidConfig)
		}
		// Modifying FixedUSD8 on an already-sealed fixed-peg feed requires timelock.
		if existing.FixedUSD8 != fixedUSD8 {
			panic(types.ErrTimelockNotElapsed)
		}
		mktFeed = existing.MarketFeedID
		porRes = existing.PoRReserveID
	}
	applyFixedPegFeed(feedID, fixedUSD8, guardFeedID, minGuardUSD8, mktFeed, porRes)
}

func ProposeFixedPegFeed(cur realm, feedID string, fixedUSD8 uint64, guardFeedID string, minGuardUSD8 uint64) {
	assertAdmin(cur)
	if feedID == "" || fixedUSD8 == 0 {
		panic(types.ErrInvalidConfig)
	}
	if raw := policies.Get(feedID); raw != nil && raw.(*FeedPolicy).FixedUSD8 == 0 {
		panic(types.ErrInvalidConfig)
	}
	validAt := time.Now().Unix() + timelockSec
	pendingFixedFeeds.Set(feedID, &pendingFixedPeg{
		FixedUSD8:    fixedUSD8,
		GuardFeedID:  guardFeedID,
		MinGuardUSD8: minGuardUSD8,
		ValidAt:      validAt,
	})
	chain.Emit("OracleV3FixedPegProposed", "feed_id", feedID, "fixed_usd8", strconv.FormatUint(fixedUSD8, 10), "valid_at", strconv.FormatInt(validAt, 10))
}

func AcceptFixedPegFeed(cur realm, feedID string) {
	assertAdmin(cur)
	raw := pendingFixedFeeds.Get(feedID)
	if raw == nil {
		panic(types.ErrNoPendingChange)
	}
	p := raw.(*pendingFixedPeg)
	if time.Now().Unix() < p.ValidAt {
		panic(types.ErrTimelockNotElapsed)
	}
	pendingFixedFeeds.Remove(feedID)
	var mktFeed, porRes string
	if curRaw := policies.Get(feedID); curRaw != nil {
		curPol := curRaw.(*FeedPolicy)
		if curPol.FixedUSD8 == 0 {
			panic(types.ErrInvalidConfig)
		}
		mktFeed = curPol.MarketFeedID
		porRes = curPol.PoRReserveID
	}
	applyFixedPegFeed(feedID, p.FixedUSD8, p.GuardFeedID, p.MinGuardUSD8, mktFeed, porRes)
}

func CancelPendingFixedPegFeed(cur realm, feedID string) {
	assertAdmin(cur)
	pendingFixedFeeds.Remove(feedID)
}

// ConfigureFixedPegMarketGuard attaches an optional live DEX market feed + PoR reserve guard
// to a fixed-peg policy to catch independent aUSD depegs (MED-04).
func ConfigureFixedPegMarketGuard(cur realm, feedID, marketFeedID, porReserveID string) {
	assertAdmin(cur)
	raw := policies.Get(feedID)
	if raw == nil || raw.(*FeedPolicy).FixedUSD8 == 0 {
		panic(types.ErrInvalidConfig)
	}
	pol := raw.(*FeedPolicy)
	pol.MarketFeedID = marketFeedID
	pol.PoRReserveID = porReserveID
	savePolicy(feedID, pol)
}

func applyFixedPegFeed(feedID string, fixedUSD8 uint64, guardFeedID string, minGuardUSD8 uint64, mktFeed, porRes string) {
	var maxGuard uint64
	if guardFeedID != "" && minGuardUSD8 > 0 && fixedUSD8 > minGuardUSD8 {
		maxGuard = fixedUSD8 + (fixedUSD8 - minGuardUSD8)
	}
	pol := &FeedPolicy{
		FeedID:           feedID,
		MaxAgeSec:        DefaultMaxAgeSec,
		SafeModeStaleSec: DefaultSafeModeStaleSec,
		FixedUSD8:        fixedUSD8,
		DepegGuardFeedID: guardFeedID,
		MinDepegGuard8:   minGuardUSD8,
		MaxDepegGuard8:   maxGuard,
		MarketFeedID:     mktFeed,
		PoRReserveID:     porRes,
	}
	savePolicy(feedID, pol)
	chain.Emit("OracleV3FixedPegConfigured", "feed_id", feedID, "fixed_usd8", strconv.FormatUint(fixedUSD8, 10), "guard", guardFeedID)
}

func RegisterInCore(cur realm, oracleID string) {
	assertAdmin(cur)
	core_v1.RegisterOracle(cross(cur), oracleID, &astroOracle{})
}

func OracleHandle() interfaces.PriceOracle { return &astroOracle{} }

func getPolicy(feedID string) *FeedPolicy {
	v := policies.Get(feedID)
	if v == nil {
		return &FeedPolicy{
			FeedID:           feedID,
			MaxAgeSec:        DefaultMaxAgeSec,
			SafeModeStaleSec: DefaultSafeModeStaleSec,
		}
	}
	return v.(*FeedPolicy)
}

// isOracleV3GlobalPaused detects oracle_v3 global pause in O(1) since oracle_v3 checks
// globalPaused before looking up the feed name.
func isOracleV3GlobalPaused() bool {
	_, err := oracle_v3.GetPriceStrict("", 1)
	return err == oracle_v3.ErrPaused
}

func checkPriceFormat(pd types_v2.PriceData) bool {
	return pd.Decimals == 8 && pd.Price > 0 && pd.Timestamp > 0
}

// VerifyFreshSingleFeed verifies a single feed without "||" pair splitting and optionally
// enforces a stricter maxAgeOverrideSec ceiling (e.g. 45s on swap_desk_v3).
func VerifyFreshSingleFeed(cur realm, feedID, obs string, maxAgeOverrideSec int64) (uint64, bool) {
	if paused || isOracleV3GlobalPaused() {
		return 0, false
	}
	singleObs, _ := splitObsPair(obs)
	return verifySingleFeedWithMaxAge(cur, feedID, singleObs, maxAgeOverrideSec)
}

func verifySingleFeed(cur realm, feedID, obs string) (uint64, bool) {
	return verifySingleFeedWithMaxAge(cur, feedID, obs, 0)
}

func checkLocalAnchorAndRecord(feedID string, pd types_v2.PriceData, devOverride uint64, anchorWindowSec int64, now int64) bool {
	if devOverride > 0 {
		if rawA := lastAcceptedPrices.Get(feedID); rawA != nil {
			anc := rawA.(*priceAnchor)
			if anc.Price > 0 && (anchorWindowSec <= 0 || now <= anc.Timestamp || now-anc.Timestamp <= anchorWindowSec) {
				if types_v2.DeviationBps(anc.Price, pd.Price) > devOverride {
					return false
				}
			}
		}
	}
	lastAcceptedPrices.Set(feedID, &priceAnchor{Price: pd.Price, Timestamp: pd.Timestamp})
	return true
}

func verifySingleFeedWithMaxAge(cur realm, feedID, obs string, maxAgeOverrideSec int64) (uint64, bool) {
	pol := getPolicy(feedID)
	now := time.Now().Unix()

	if pol.FixedUSD8 > 0 {
		effPx := pol.FixedUSD8
		if pol.DepegGuardFeedID != "" {
			guardPol := getPolicy(pol.DepegGuardFeedID)
			gp, gOk := verifyOracleFeed(cur, pol.DepegGuardFeedID, obs, guardPol.MaxAgeSec, guardPol.SafeModeStaleSec, guardPol.MaxDevOverrideBp, now, maxAgeOverrideSec)
			if !gOk {
				return 0, false
			}
			// Non-freezing depeg valuation: if guard drops below MinDepegGuard8, return min(FixedUSD8, gp)
			// so Liquidate remains live while IsSafeMode() blocks new borrows/swaps.
			if pol.MinDepegGuard8 > 0 && gp < pol.MinDepegGuard8 {
				effPx = fp.MinU64(effPx, gp)
			}
		}
		if pol.MarketFeedID != "" {
			mktPol := getPolicy(pol.MarketFeedID)
			if mp, mOk := verifyOracleFeed(cur, pol.MarketFeedID, "", mktPol.MaxAgeSec, mktPol.SafeModeStaleSec, mktPol.MaxDevOverrideBp, now, maxAgeOverrideSec); mOk && mp > 0 {
				effPx = fp.MinU64(effPx, mp)
			} else if !mOk {
				return 0, false
			}
		}
		return effPx, true
	}

	return verifyOracleFeed(cur, feedID, obs, pol.MaxAgeSec, pol.SafeModeStaleSec, pol.MaxDevOverrideBp, now, maxAgeOverrideSec)
}

func verifyOracleFeed(cur realm, feedID, obs string, maxAgeSec, safeModeStaleSec int64, devOverride uint64, now int64, maxAgeOverrideSec int64) (uint64, bool) {
	if paused || isOracleV3GlobalPaused() {
		return 0, false
	}
	effMaxAge := maxAgeSec
	if maxAgeOverrideSec > 0 && (effMaxAge <= 0 || maxAgeOverrideSec < effMaxAge) {
		effMaxAge = maxAgeOverrideSec
	}
	if obs == "" {
		pd, err := oracle_v3.GetPriceStrict(feedID, effMaxAge)
		if err != nil || !checkPriceFormat(pd) {
			return 0, false
		}
		if !checkLocalAnchorAndRecord(feedID, pd, devOverride, safeModeStaleSec, now) {
			return 0, false
		}
		return pd.Price, true
	}

	prev, prevErr := oracle_v3.GetLatestPrice(feedID)
	var minTs int64
	if prevErr == nil && prev.Timestamp > 0 {
		minTs = prev.Timestamp
		if minTs > now {
			minTs = now
		}
	}
	pd, err := oracle_v3.VerifyAndUpdatePullBase64(cross(cur), obs, minTs, effMaxAge)
	// CRITICAL: oracle_v3.VerifyAndUpdatePullBase64 decodes FeedID from the Merkle leaf and does
	// NOT take feedID as a parameter. Strictly enforce pd.FeedID == feedID to prevent cross-feed spoofing.
	if err != nil || !checkPriceFormat(pd) || pd.FeedID != feedID {
		return 0, false
	}
	if maxAgeOverrideSec > 0 && now > pd.Timestamp && now-pd.Timestamp > maxAgeOverrideSec {
		return 0, false
	}
	// GNO-C4 stateless guard: on ErrReplayTimestamp (RoundID == 0), ONLY accept an exact match
	// to the already-committed oracle_v3 round so mixed-age signer subsets cannot bypass TWAP checks.
	if pd.RoundID == 0 {
		if prevErr != nil || prev.Price == 0 || pd.Timestamp != prev.Timestamp || pd.Price != prev.Price {
			return 0, false
		}
	}
	// Enforce MaxDevOverrideBp against BOTH oracle_v3 prev round AND adapter-local anchor (MED-01).
	if devOverride > 0 && prevErr == nil && prev.Price > 0 {
		if types_v2.DeviationBps(prev.Price, pd.Price) > devOverride {
			return 0, false
		}
	}
	if !checkLocalAnchorAndRecord(feedID, pd, devOverride, safeModeStaleSec, now) {
		return 0, false
	}
	return pd.Price, true
}

func splitObsPair(packedObs string) (string, string) {
	idx := strings.Index(packedObs, "||")
	if idx < 0 {
		return packedObs, ""
	}
	return packedObs[:idx], packedObs[idx+2:]
}

func (a *astroOracle) GetPriceUSD8(cur realm, collFeedID, loanFeedID, packedObs string) (uint64, uint64, bool) {
	if paused || isOracleV3GlobalPaused() {
		return 0, 0, false
	}
	collObs, loanObs := splitObsPair(packedObs)
	collUSD8, okC := verifySingleFeed(cur, collFeedID, collObs)
	if !okC {
		return 0, 0, false
	}
	loanUSD8, okL := verifySingleFeed(cur, loanFeedID, loanObs)
	if !okL {
		return 0, 0, false
	}
	return collUSD8, loanUSD8, true
}

func (a *astroOracle) GetPriceReadOnly(collFeedID, loanFeedID string) (uint64, uint64, bool) {
	cP, cStale := readFeedLatest(collFeedID)
	lP, lStale := readFeedLatest(loanFeedID)
	return cP, lP, cStale || lStale
}

func readFeedLatest(feedID string) (uint64, bool) {
	if paused || isOracleV3GlobalPaused() {
		return 0, true
	}
	pol := getPolicy(feedID)
	if pol.FixedUSD8 > 0 {
		if pol.DepegGuardFeedID != "" {
			guardPol := getPolicy(pol.DepegGuardFeedID)
			pd, err := oracle_v3.GetPriceStrict(pol.DepegGuardFeedID, guardPol.SafeModeStaleSec)
			if err != nil || !checkPriceFormat(pd) || (pol.MinDepegGuard8 > 0 && pd.Price < pol.MinDepegGuard8) {
				return 0, true
			}
		}
		return pol.FixedUSD8, false
	}
	pd, err := oracle_v3.GetPriceStrict(feedID, pol.SafeModeStaleSec)
	if err == nil && checkPriceFormat(pd) {
		return pd.Price, false
	}
	if err == oracle_v3.ErrStalePrice {
		lpd, lerr := oracle_v3.GetLatestPrice(feedID)
		if lerr == nil && checkPriceFormat(lpd) {
			return lpd.Price, true
		}
	}
	return 0, true
}

func (a *astroOracle) AssertBridgeHealthy(reserveID string) {
	if reserveID == "" {
		return
	}
	ok, _ := por_v2.AssertMintAllowed(reserveID, 0)
	if !ok {
		panic(types.ErrBridgeUnhealthy)
	}
}

func (a *astroOracle) IsSafeMode(feedID string) bool {
	if paused || isOracleV3GlobalPaused() {
		return true
	}
	pol := getPolicy(feedID)
	if pol.FixedUSD8 > 0 {
		if pol.PoRReserveID != "" {
			if okP, _ := por_v2.AssertMintAllowed(pol.PoRReserveID, 0); !okP {
				return true
			}
		}
		if pol.DepegGuardFeedID != "" {
			guardPol := getPolicy(pol.DepegGuardFeedID)
			pd, err := oracle_v3.GetPriceStrict(pol.DepegGuardFeedID, guardPol.SafeModeStaleSec)
			if err != nil || !checkPriceFormat(pd) ||
				(pol.MinDepegGuard8 > 0 && pd.Price < pol.MinDepegGuard8) ||
				(pol.MaxDepegGuard8 > 0 && pd.Price > pol.MaxDepegGuard8) {
				return true
			}
		}
		if pol.MarketFeedID != "" {
			mktPol := getPolicy(pol.MarketFeedID)
			pd, err := oracle_v3.GetPriceStrict(pol.MarketFeedID, mktPol.SafeModeStaleSec)
			if err != nil || !checkPriceFormat(pd) ||
				(pol.MinDepegGuard8 > 0 && pd.Price < pol.MinDepegGuard8) {
				return true
			}
		}
		return false
	}
	pd, err := oracle_v3.GetPriceStrict(feedID, pol.SafeModeStaleSec)
	return err != nil || !checkPriceFormat(pd)
}

// ExportOracleAdapterJSON exposes configured policies, safe-mode status, and latest prices for indexers & UI.
func ExportOracleAdapterJSON() string {
	var b strings.Builder
	ora := &astroOracle{}
	b.WriteString(`{"oracle_version":"v3","paused":` + strconv.FormatBool(paused) +
		`,"oracle_v2_paused":false` +
		`,"oracle_v3_paused":` + strconv.FormatBool(isOracleV3GlobalPaused()) +
		`,"feeds":[`)
	for i, fid := range feedOrder {
		if i > 0 {
			b.WriteByte(',')
		}
		pol := policies.Get(fid).(*FeedPolicy)
		latest, _ := readFeedLatest(fid)
		b.WriteString(`{"feed_id":` + strconv.Quote(pol.FeedID) +
			`,"max_age_sec":` + strconv.FormatInt(pol.MaxAgeSec, 10) +
			`,"safe_mode_stale_sec":` + strconv.FormatInt(pol.SafeModeStaleSec, 10) +
			`,"fixed_usd8":` + strconv.FormatUint(pol.FixedUSD8, 10) +
			`,"depeg_guard_feed_id":` + strconv.Quote(pol.DepegGuardFeedID) +
			`,"min_depeg_guard8":` + strconv.FormatUint(pol.MinDepegGuard8, 10) +
			`,"latest_price_usd8":` + strconv.FormatUint(latest, 10) +
			`,"is_safe_mode":` + strconv.FormatBool(ora.IsSafeMode(fid)) + `}`)
	}
	b.WriteString(`]}`)
	return b.String()
}
