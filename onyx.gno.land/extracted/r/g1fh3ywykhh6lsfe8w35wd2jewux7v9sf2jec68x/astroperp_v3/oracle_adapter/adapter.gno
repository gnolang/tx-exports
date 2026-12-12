// Package oracle_adapter wraps AstroOracle v2 (oracle_v2) for AstroPerp.
// It enforces strict freshness clamped to FeedConfig.MaxPublishAgeSec,
// closes the RoundID == 0 ErrReplayTimestamp deviation/TWAP bypass in oracle_v2,
// and supports optional GnoSwap CLMM external TWAP cross-checking.
package oracle_adapter

import (
	"chain"
	"errors"
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/ringbuf_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/oracle_v2"
)

const (
	DefaultInitialAdmin     = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	DefaultMaxAgeSec  int64 = 30
)

var (
	ErrUnauthorized       = errors.New("oracle_adapter: unauthorized caller")
	ErrInvalidAddress     = errors.New("oracle_adapter: invalid address")
	ErrNoPendingAdmin     = errors.New("oracle_adapter: no pending admin")
	ErrPaused             = errors.New("oracle_adapter: adapter is paused")
	ErrInvalidConfig      = errors.New("oracle_adapter: invalid feed config")
	ErrEmptyPayload       = errors.New("oracle_adapter: packed observations required")
	ErrStaleTick          = errors.New("oracle_adapter: verified tick outside allowed age or commit bounds")
	ErrDeviationGuard     = errors.New("oracle_adapter: RoundID==0 tick exceeds deviation guard")
	ErrRingTWAPGuard      = errors.New("oracle_adapter: price diverges from ring-buffer TWAP")
	ErrExternalTWAPGuard  = errors.New("oracle_adapter: price diverges from external TWAP")
	ErrUnexpectedRoundAge = errors.New("oracle_adapter: tick timestamp exceeds maxTs")
)

// TWAPReader matches gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/gnoswap_twap.Adapter.
type TWAPReader interface {
	GetTWAP(feedID string, windowSec int64) (uint64, bool)
}

// FeedPolicy defines per-feed safety overrides enforced by the adapter.
type FeedPolicy struct {
	FeedID             string
	MaxAgeSec          int64
	MaxDevOverrideBps  uint64 // 0 = inherit oracle_v2.EffectiveMaxDeviationBps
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
		panic(ErrUnauthorized)
	}
}

func assertAdminOrGuardian(cur realm) {
	caller := cur.Previous().Address()
	if caller != admin && caller != guardian {
		panic(ErrUnauthorized)
	}
}

// --- Governance ---

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() {
		panic(ErrInvalidAddress)
	}
	pendingAdmin = candidate
	chain.Emit("AdminProposed", "current", admin.String(), "pending", candidate.String())
}

func AcceptAdmin(cur realm) {
	if pendingAdmin == "" {
		panic(ErrNoPendingAdmin)
	}
	caller := cur.Previous().Address()
	if caller != pendingAdmin {
		panic(ErrUnauthorized)
	}
	prev := admin
	admin = caller
	pendingAdmin = ""
	chain.Emit("AdminAccepted", "from", prev.String(), "to", admin.String())
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = ""
	chain.Emit("AdminProposalCancelled", "by", admin.String())
}

func SetGuardian(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic(ErrInvalidAddress)
	}
	prev := guardian
	guardian = addr
	chain.Emit("GuardianUpdated", "from", prev.String(), "to", addr.String())
}

func EmergencyPause(cur realm) {
	assertAdminOrGuardian(cur)
	paused = true
	chain.Emit("EmergencyPaused", "by", cur.Previous().Address().String())
}

func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	paused = p
	chain.Emit("PausedSet", "paused", strconv.FormatBool(p))
}

// ConfigureFeed stores per-feed freshness, deviation override, and ring-buffer TWAP policy.
func ConfigureFeed(
	cur realm,
	feedID string,
	maxAgeSec int64,
	maxDevOverrideBps uint64,
	enableRingTWAP bool,
	ringTWAPWindowSec int64,
	ringTWAPMinSamples int,
	maxRingTWAPDevBps uint64,
) {
	assertAdmin(cur)
	if strings.TrimSpace(feedID) == "" || maxAgeSec <= 0 {
		panic(ErrInvalidConfig)
	}
	if enableRingTWAP && (ringTWAPWindowSec <= 0 || ringTWAPMinSamples < 1 || maxRingTWAPDevBps == 0) {
		panic(ErrInvalidConfig)
	}
	policies.Set(feedID, FeedPolicy{
		FeedID:             feedID,
		MaxAgeSec:          maxAgeSec,
		MaxDevOverrideBps:  maxDevOverrideBps,
		EnableRingTWAP:     enableRingTWAP,
		RingTWAPWindowSec:  ringTWAPWindowSec,
		RingTWAPMinSamples: ringTWAPMinSamples,
		MaxRingTWAPDevBps:  maxRingTWAPDevBps,
	})
	chain.Emit("FeedPolicyConfigured", "feed_id", feedID, "max_age_sec", strconv.FormatInt(maxAgeSec, 10))
}

// BindExternalTWAP binds a GnoSwap CLMM or compatible TWAPReader cross-check to feedID.
func BindExternalTWAP(cur realm, feedID string, reader TWAPReader, windowSec int64, maxDevBps uint64) {
	assertAdmin(cur)
	if strings.TrimSpace(feedID) == "" || reader == nil || windowSec <= 0 || maxDevBps == 0 {
		panic(ErrInvalidConfig)
	}
	extTWAPs.Set(feedID, externalTWAPBinding{
		reader:    reader,
		windowSec: windowSec,
		maxDevBps: maxDevBps,
	})
	chain.Emit("ExternalTWAPBound", "feed_id", feedID, "window_sec", strconv.FormatInt(windowSec, 10), "max_dev_bps", strconv.FormatUint(maxDevBps, 10))
}

func ClearExternalTWAP(cur realm, feedID string) {
	assertAdmin(cur)
	extTWAPs.Remove(feedID)
	chain.Emit("ExternalTWAPCleared", "feed_id", feedID)
}

func getPolicy(feedID string) FeedPolicy {
	if v := policies.Get(feedID); v != nil {
		return v.(FeedPolicy)
	}
	return FeedPolicy{
		FeedID:    feedID,
		MaxAgeSec: DefaultMaxAgeSec,
	}
}

func resolveEffectiveMaxAge(feedID string, requested int64, feedCfg types_v2.FeedConfig) int64 {
	pol := getPolicy(feedID)
	age := pol.MaxAgeSec
	if age <= 0 {
		age = DefaultMaxAgeSec
	}
	if requested > 0 && requested < age {
		age = requested
	}
	if feedCfg.MaxPublishAgeSec > 0 && age > feedCfg.MaxPublishAgeSec {
		age = feedCfg.MaxPublishAgeSec
	}
	return age
}

func enforcePostVerificationGuards(feedID string, pd types_v2.PriceData, minTs, maxTs, effAge, now int64, enforceReplayDeviation, requireLatestOrNewer bool) {
	if pd.Price == 0 {
		panic(ErrStaleTick)
	}
	if minTs > 0 && pd.Timestamp < minTs {
		panic(ErrStaleTick)
	}
	if maxTs > 0 && pd.Timestamp > maxTs {
		panic(ErrUnexpectedRoundAge)
	}
	if effAge > 0 && now-pd.Timestamp > effAge {
		panic(ErrStaleTick)
	}

	pol := getPolicy(feedID)

	// Guard against past-tick replay when requireLatestOrNewer is set, and explicitly guard
	// RoundID == 0 (or stateless VerifyPricePacked) against oracle_v2's replay-branch deviation bypass.
	if enforceReplayDeviation || requireLatestOrNewer {
		latest, err := oracle_v2.GetLatestPrice(feedID)
		if err == nil && latest.Price > 0 {
			if requireLatestOrNewer && latest.Timestamp > 0 && pd.Timestamp < latest.Timestamp {
				panic(ErrStaleTick)
			}
			if enforceReplayDeviation {
				effDev := pol.MaxDevOverrideBps
				if effDev == 0 {
					var devErr error
					effDev, devErr = oracle_v2.EffectiveMaxDeviationBps(feedID, now)
					if devErr != nil {
						panic(devErr)
					}
				}
				if effDev > 0 && types_v2.DeviationBps(latest.Price, pd.Price) > effDev {
					panic(ErrDeviationGuard)
				}
			}
		}
	}

	if pol.EnableRingTWAP && pol.MaxRingTWAPDevBps > 0 {
		twap, err := oracle_v2.GetTWAPStrict(feedID, pol.RingTWAPWindowSec, effAge, pol.RingTWAPMinSamples)
		if err == nil && twap > 0 {
			if types_v2.DeviationBps(twap, pd.Price) > pol.MaxRingTWAPDevBps {
				panic(ErrRingTWAPGuard)
			}
		} else if err != nil && err != oracle_v2.ErrInsufficientSamples && err != oracle_v2.ErrNoPriceData && err != ringbuf_v2.ErrNoWindowSamples {
			panic(err)
		}
	}

	if v := extTWAPs.Get(feedID); v != nil {
		b := v.(externalTWAPBinding)
		if twap, valid := b.reader.GetTWAP(feedID, b.windowSec); valid && twap > 0 {
			if types_v2.DeviationBps(twap, pd.Price) > b.maxDevBps {
				panic(ErrExternalTWAPGuard)
			}
		}
	}
}

func verifyAndFetchInternal(cur realm, feedID, packedObs string, minTs, maxTs, maxAgeSec int64, requireLatestOrNewer bool) types_v2.PriceData {
	if paused {
		panic(ErrPaused)
	}
	if strings.TrimSpace(packedObs) == "" {
		panic(ErrEmptyPayload)
	}
	feedCfg, err := oracle_v2.GetFeedConfig(feedID)
	if err != nil {
		panic(err)
	}
	effAge := resolveEffectiveMaxAge(feedID, maxAgeSec, feedCfg)
	now := time.Now().Unix()

	pd, err := oracle_v2.VerifyAndUpdateIfNewer(cross(cur), feedID, packedObs, minTs, effAge)
	if err != nil {
		panic(err)
	}
	enforcePostVerificationGuards(feedID, pd, minTs, maxTs, effAge, now, pd.RoundID == 0, requireLatestOrNewer)
	return pd
}

// VerifyAndFetch verifies packedObs via oracle_v2.VerifyAndUpdateIfNewer, updates ringbuf if newer,
// and closes the RoundID == 0 deviation/TWAP bypass.
func VerifyAndFetch(cur realm, feedID, packedObs string, minTs, maxTs, maxAgeSec int64) types_v2.PriceData {
	return verifyAndFetchInternal(cur, feedID, packedObs, minTs, maxTs, maxAgeSec, false)
}

// VerifyLatestOrNewer behaves like VerifyAndFetch and additionally rejects ticks older than
// the latest recorded oracle_v2 timestamp for feedID (preventing RoundID == 0 past-tick replay).
func VerifyLatestOrNewer(cur realm, feedID, packedObs string, minTs, maxTs, maxAgeSec int64) types_v2.PriceData {
	return verifyAndFetchInternal(cur, feedID, packedObs, minTs, maxTs, maxAgeSec, true)
}

// VerifyStateless verifies packedObs against oracle_v2 without mutating oracle state,
// enforcing age, commit-window, deviation, and TWAP bounds.
func VerifyStateless(feedID, packedObs string, minTs, maxTs, maxAgeSec int64) types_v2.PriceData {
	if paused {
		panic(ErrPaused)
	}
	if strings.TrimSpace(packedObs) == "" {
		panic(ErrEmptyPayload)
	}
	feedCfg, err := oracle_v2.GetFeedConfig(feedID)
	if err != nil {
		panic(err)
	}
	effAge := resolveEffectiveMaxAge(feedID, maxAgeSec, feedCfg)
	now := time.Now().Unix()

	pd, err := oracle_v2.VerifyPricePacked(feedID, packedObs)
	if err != nil {
		panic(err)
	}
	enforcePostVerificationGuards(feedID, pd, minTs, maxTs, effAge, now, true, false)
	return pd
}

// ReadLatestStrict reads the latest committed oracle_v2 round enforcing strict freshness.
func ReadLatestStrict(feedID string, maxAgeSec int64) types_v2.PriceData {
	if paused {
		panic(ErrPaused)
	}
	feedCfg, err := oracle_v2.GetFeedConfig(feedID)
	if err != nil {
		panic(err)
	}
	effAge := resolveEffectiveMaxAge(feedID, maxAgeSec, feedCfg)
	pd, err := oracle_v2.GetPriceStrict(feedID, effAge)
	if err != nil {
		panic(err)
	}
	return pd
}

// ReadLatestBestEffort returns the latest recorded oracle_v2 round without panicking.
func ReadLatestBestEffort(feedID string) (types_v2.PriceData, bool) {
	pd, err := oracle_v2.GetLatestPrice(feedID)
	if err != nil {
		return types_v2.PriceData{}, false
	}
	return pd, true
}

func Admin() address        { return admin }
func PendingAdmin() address { return pendingAdmin }
func Guardian() address     { return guardian }
func IsPaused() bool        { return paused }
func Policy(feedID string) FeedPolicy { return getPolicy(feedID) }

func ExportAdapterJSON() string {
	var b strings.Builder
	b.WriteString(`{"paused":`)
	b.WriteString(strconv.FormatBool(paused))
	b.WriteString(`,"admin":"`)
	b.WriteString(types_v2.EscapeJSON(admin.String()))
	b.WriteString(`","guardian":"`)
	b.WriteString(types_v2.EscapeJSON(guardian.String()))
	b.WriteString(`","policies":[`)

	var keys []string
	policies.Iterate("", "", func(key string, _ any) bool {
		keys = append(keys, key)
		return false
	})
	sort.Strings(keys)
	for i, k := range keys {
		if i > 0 {
			b.WriteByte(',')
		}
		v := policies.Get(k)
		p := v.(FeedPolicy)
		b.WriteString(`{"feed_id":"`)
		b.WriteString(types_v2.EscapeJSON(p.FeedID))
		b.WriteString(`","max_age_sec":`)
		b.WriteString(strconv.FormatInt(p.MaxAgeSec, 10))
		b.WriteString(`,"max_dev_override_bps":`)
		b.WriteString(strconv.FormatUint(p.MaxDevOverrideBps, 10))
		b.WriteString(`,"enable_ring_twap":`)
		b.WriteString(strconv.FormatBool(p.EnableRingTWAP))
		b.WriteString(`,"has_external_twap":`)
		b.WriteString(strconv.FormatBool(extTWAPs.Has(p.FeedID)))
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# AstroPerp Oracle Adapter\n\n")
	b.WriteString("- **Paused:** " + strconv.FormatBool(paused) + "\n")
	b.WriteString("- **Default Max Age:** " + strconv.FormatInt(DefaultMaxAgeSec, 10) + "s\n")
	b.WriteString("- **Admin:** `" + admin.String() + "`\n")
	b.WriteString("- **Guardian:** `" + guardian.String() + "`\n")
	b.WriteString("- **Configured Policies:** " + strconv.Itoa(policies.Size()) + "\n")
	b.WriteString("- **External TWAP Bindings:** " + strconv.Itoa(extTWAPs.Size()) + "\n")
	return b.String()
}
