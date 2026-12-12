package oracle_v3

import (
	"chain"
	"chain/runtime"
	"errors"
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/codec_v3"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/ringbuf_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/verifier_v3"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/committee"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/fee_escrow"
)

const (
	MaxFeedIDLen               = 64
	MaxHistoryCap              = 256
	MaxDeviationHardCapBps     = uint64(5000)
	DefaultDeviationCeilingBps = uint64(3000)
	DefaultMaxPublishAgeSec    = int64(60)
	DefaultMaxFutureSkewSec    = int64(15)
	DefaultInitialAdmin        = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
)

var (
	ErrUnauthorized       = errors.New("astrooracle_v3: unauthorized caller")
	ErrInvalidAddress     = errors.New("astrooracle_v3: invalid address")
	ErrPaused             = errors.New("astrooracle_v3: oracle is paused")
	ErrFeedPaused         = errors.New("astrooracle_v3: feed is paused")
	ErrFeedExists         = errors.New("astrooracle_v3: feed already registered")
	ErrFeedNotFound       = errors.New("astrooracle_v3: feed not found")
	ErrInvalidFeedConfig  = errors.New("astrooracle_v3: invalid feed configuration")
	ErrNoPriceData        = errors.New("astrooracle_v3: no price available")
	ErrStalePrice         = errors.New("astrooracle_v3: price exceeds max allowed age")
	ErrCircuitBreaker     = errors.New("astrooracle_v3: price jump exceeds effective max deviation")
	ErrRoundNotFound      = errors.New("astrooracle_v3: round not found in ring buffer")
	ErrNoPendingAdmin     = errors.New("astrooracle_v3: no pending admin handover")
	ErrInsufficientSamples = errors.New("astrooracle_v3: insufficient samples in twap window")
	ErrPriceOverflow      = errors.New("astrooracle_v3: scaled price overflows uint64")
	ErrDecimalsMismatch   = errors.New("astrooracle_v3: leaf decimals mismatch feed config")
	ErrInvalidPrice       = errors.New("astrooracle_v3: leaf price must be positive")
	ErrReplayTimestamp    = errors.New("astrooracle_v3: report timestamp not newer than latest round")
)

type feedState struct {
	numericID   uint16
	config      types_v2.FeedConfig
	history     *ringbuf_v2.RingBuffer
	lastRoundID uint64
	lastBatchTs int64
}

var (
	selfPkgPath       string
	admin             address
	pendingAdmin      address
	guardian          address
	globalPaused      bool
	maxPublishAgeSec  int64
	maxFutureSkewSec  int64
	feeEscrowEnabled  bool
	requireFeePayment bool

	feedsByName map[string]*feedState
	feedsByID   map[uint16]*feedState
)

func init(cur realm) {
	selfPkgPath = cur.PkgPath()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	guardian = deployer
	maxPublishAgeSec = DefaultMaxPublishAgeSec
	maxFutureSkewSec = DefaultMaxFutureSkewSec
	feedsByName = make(map[string]*feedState)
	feedsByID = make(map[uint16]*feedState)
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

// --- Governance & RBAC ---

func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	if !newAdmin.IsValid() {
		panic(ErrInvalidAddress)
	}
	prev := admin
	admin = newAdmin
	pendingAdmin = ""
	chain.Emit("OracleV3AdminTransferred", "from", prev.String(), "to", newAdmin.String())
}

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() {
		panic(ErrInvalidAddress)
	}
	pendingAdmin = candidate
	chain.Emit("OracleV3AdminProposed", "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
	if !pendingAdmin.IsValid() {
		panic(ErrNoPendingAdmin)
	}
	caller := cur.Previous().Address()
	if caller != pendingAdmin {
		panic(ErrUnauthorized)
	}
	prev := admin
	admin = caller
	pendingAdmin = ""
	chain.Emit("OracleV3AdminAccepted", "from", prev.String(), "to", admin.String())
}

func SetGuardian(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic(ErrInvalidAddress)
	}
	guardian = addr
	chain.Emit("OracleV3GuardianUpdated", "guardian", addr.String())
}

func EmergencyPause(cur realm) {
	assertAdminOrGuardian(cur)
	globalPaused = true
	chain.Emit("OracleV3Paused", "by", cur.Previous().Address().String())
}

func EmergencyPauseFeed(cur realm, feedName string) {
	assertAdminOrGuardian(cur)
	fs, ok := feedsByName[feedName]
	if !ok {
		panic(ErrFeedNotFound)
	}
	fs.config.Paused = true
	chain.Emit("OracleV3FeedPaused", "feed_id", feedName, "by", cur.Previous().Address().String())
}

func SetPaused(cur realm, paused bool) {
	assertAdmin(cur)
	globalPaused = paused
	chain.Emit("OracleV3GlobalPauseSet", "paused", strconv.FormatBool(paused))
}

func SetFeedPaused(cur realm, feedName string, paused bool) {
	assertAdmin(cur)
	fs, ok := feedsByName[feedName]
	if !ok {
		panic(ErrFeedNotFound)
	}
	fs.config.Paused = paused
	chain.Emit("OracleV3FeedPauseSet", "feed_id", feedName, "paused", strconv.FormatBool(paused))
}

func SetVerificationWindow(cur realm, publishAgeSec, futureSkewSec int64) {
	assertAdmin(cur)
	if publishAgeSec <= 0 || futureSkewSec < 0 {
		panic(ErrInvalidFeedConfig)
	}
	maxPublishAgeSec = publishAgeSec
	maxFutureSkewSec = futureSkewSec
	chain.Emit(
		"OracleV3WindowUpdated",
		"max_publish_age_sec", strconv.FormatInt(publishAgeSec, 10),
		"max_future_skew_sec", strconv.FormatInt(futureSkewSec, 10),
	)
}

func SetFeePolicy(cur realm, enabled, requirePayment bool) {
	assertAdmin(cur)
	feeEscrowEnabled = enabled
	requireFeePayment = requirePayment
	chain.Emit(
		"OracleV3FeePolicyUpdated",
		"enabled", strconv.FormatBool(enabled),
		"require_payment", strconv.FormatBool(requirePayment),
	)
}

// --- Feed Registry ---

func validateFeedConfigBounds(heartbeatSec int64, maxDevBps, maxDevCeilingBps uint64, historyCap int) error {
	if heartbeatSec <= 0 {
		return ErrInvalidFeedConfig
	}
	if maxDevBps > MaxDeviationHardCapBps || maxDevCeilingBps > MaxDeviationHardCapBps {
		return ErrInvalidFeedConfig
	}
	if maxDevCeilingBps > 0 && maxDevBps > maxDevCeilingBps {
		return ErrInvalidFeedConfig
	}
	if historyCap < 1 || historyCap > MaxHistoryCap {
		return ErrInvalidFeedConfig
	}
	return nil
}

func RegisterFeed(
	cur realm,
	numericID uint16,
	feedName string,
	decimals uint8,
	heartbeatSec int64,
	maxDevBps, maxDevCeilingBps, devStepBpsPerHr uint64,
	historyCap int,
) {
	assertAdmin(cur)
	cleanName := strings.TrimSpace(feedName)
	if numericID == 0 || cleanName == "" || len(cleanName) > MaxFeedIDLen {
		panic(ErrInvalidFeedConfig)
	}
	if _, exists := feedsByName[cleanName]; exists {
		panic(ErrFeedExists)
	}
	if _, exists := feedsByID[numericID]; exists {
		panic(ErrFeedExists)
	}
	if decimals == 0 || decimals > 18 {
		panic(ErrInvalidFeedConfig)
	}
	if err := validateFeedConfigBounds(heartbeatSec, maxDevBps, maxDevCeilingBps, historyCap); err != nil {
		panic(err)
	}

	cfg := types_v2.FeedConfig{
		FeedID:                 cleanName,
		Decimals:               decimals,
		HeartbeatSec:           heartbeatSec,
		MaxDeviationBps:        maxDevBps,
		MaxDeviationCeilingBps: maxDevCeilingBps,
		DeviationStepBpsPerHr:  devStepBpsPerHr,
		MaxPublishAgeSec:       maxPublishAgeSec,
		MaxFutureSkewSec:       maxFutureSkewSec,
		MaxTimestampSpreadSec:  0,
		HistoryCap:             historyCap,
		Paused:                 false,
	}
	fs := &feedState{
		numericID: numericID,
		config:    cfg,
		history:   ringbuf_v2.New(historyCap),
	}
	feedsByName[cleanName] = fs
	feedsByID[numericID] = fs
	chain.Emit(
		"OracleV3FeedRegistered",
		"numeric_id", strconv.Itoa(int(numericID)),
		"feed_id", cleanName,
		"decimals", strconv.Itoa(int(decimals)),
	)
}

func UpdateFeedConfig(
	cur realm,
	feedName string,
	heartbeatSec int64,
	maxDevBps, maxDevCeilingBps, devStepBpsPerHr uint64,
) {
	assertAdmin(cur)
	fs, ok := feedsByName[feedName]
	if !ok {
		panic(ErrFeedNotFound)
	}
	if err := validateFeedConfigBounds(heartbeatSec, maxDevBps, maxDevCeilingBps, fs.config.HistoryCap); err != nil {
		panic(err)
	}
	fs.config.HeartbeatSec = heartbeatSec
	fs.config.MaxDeviationBps = maxDevBps
	fs.config.MaxDeviationCeilingBps = maxDevCeilingBps
	fs.config.DeviationStepBpsPerHr = devStepBpsPerHr
	chain.Emit("OracleV3FeedConfigUpdated", "feed_id", feedName)
}

func effectiveMaxDevLocked(fs *feedState, now int64) uint64 {
	base := fs.config.MaxDeviationBps
	if base == 0 {
		return 0
	}
	if fs.config.DeviationStepBpsPerHr == 0 {
		return base
	}
	latest, hasLatest := fs.history.Latest()
	if !hasLatest || now <= latest.Timestamp {
		return base
	}
	elapsedHours := uint64(now-latest.Timestamp) / 3600
	if elapsedHours == 0 {
		return base
	}
	ceiling := fs.config.MaxDeviationCeilingBps
	if ceiling == 0 {
		ceiling = DefaultDeviationCeilingBps
		if base > ceiling {
			ceiling = base
		}
	}
	if ceiling > MaxDeviationHardCapBps {
		ceiling = MaxDeviationHardCapBps
	}
	bonus := types_v2.Mul64(elapsedHours, fs.config.DeviationStepBpsPerHr)
	sum, ov := types_v2.U128{Lo: base}.Add(bonus)
	if ov || sum.Hi != 0 || sum.Lo > ceiling {
		return ceiling
	}
	return sum.Lo
}

func commitLeafLocked(fs *feedState, leaf codec_v3.FeedLeaf, meta verifier_v3.VerifiedReportMeta, now int64, bypassDev bool) (types_v2.PriceData, error) {
	if fs.config.Paused {
		return types_v2.PriceData{}, ErrFeedPaused
	}
	if leaf.Price == 0 {
		return types_v2.PriceData{}, ErrInvalidPrice
	}
	if leaf.Decimals != fs.config.Decimals {
		return types_v2.PriceData{}, ErrDecimalsMismatch
	}
	if meta.Timestamp <= fs.lastBatchTs {
		return types_v2.PriceData{}, ErrReplayTimestamp
	}
	if latest, hasLatest := fs.history.Latest(); hasLatest && !bypassDev {
		effMax := effectiveMaxDevLocked(fs, now)
		if effMax > 0 && types_v2.DeviationBps(latest.Price, leaf.Price) > effMax {
			return types_v2.PriceData{}, ErrCircuitBreaker
		}
	}

	fs.lastRoundID++
	fs.lastBatchTs = meta.Timestamp
	pd := types_v2.PriceData{
		FeedID:      fs.config.FeedID,
		Price:       leaf.Price,
		Decimals:    fs.config.Decimals,
		Timestamp:   meta.Timestamp,
		BlockHeight: runtime.ChainHeight(),
		RoundID:     fs.lastRoundID,
		SignerCount: meta.SignerCount,
	}
	fs.history.Push(pd)
	return pd, nil
}

func settleEscrowIfEnabled(cur realm, sponsor address, meta verifier_v3.VerifiedReportMeta) {
	if !feeEscrowEnabled {
		return
	}
	if requireFeePayment {
		fee_escrow.SettleReport(cross(cur), sponsor, meta.CommitteeEpoch, meta.SignerMask)
	} else {
		fee_escrow.TrySettleReport(cross(cur), sponsor, meta.CommitteeEpoch, meta.SignerMask)
	}
}

func applyBatchLocked(cur realm, verified verifier_v3.VerifiedBatchReport, bypassDev bool) (int, int) {
	sponsor := cur.Previous().Address()
	now := time.Now().Unix()
	updated := 0
	skipped := 0
	settled := false

	for _, leaf := range verified.Feeds {
		fs, ok := feedsByID[leaf.FeedID]
		if !ok {
			skipped++
			continue
		}
		if _, err := commitLeafLocked(fs, leaf, verified.Meta, now, bypassDev); err != nil {
			skipped++
			continue
		}
		if !settled {
			settleEscrowIfEnabled(cur, sponsor, verified.Meta)
			settled = true
		}
		updated++
	}

	chain.Emit(
		"OracleV3BatchUpdated",
		"epoch", strconv.FormatUint(verified.Meta.CommitteeEpoch, 10),
		"timestamp", strconv.FormatInt(verified.Meta.Timestamp, 10),
		"updated", strconv.Itoa(updated),
		"skipped", strconv.Itoa(skipped),
		"signers", strconv.Itoa(verified.Meta.SignerCount),
	)
	return updated, skipped
}

// --- Batch & Pull Entrypoints ---

// UpdateBatch verifies a binary v3 BatchEnvelope once and best-effort updates all valid feeds.
func UpdateBatch(cur realm, raw []byte) (int, int) {
	if globalPaused {
		panic(ErrPaused)
	}
	verified, err := committee.VerifyBatchForRealm(selfPkgPath, raw, maxPublishAgeSec, maxFutureSkewSec)
	if err != nil {
		panic(err)
	}
	return applyBatchLocked(cur, verified, false)
}

// UpdateBatchBase64 verifies a Base64 v3 BatchEnvelope once and best-effort updates all valid feeds.
func UpdateBatchBase64(cur realm, encoded string) (int, int) {
	if globalPaused {
		panic(ErrPaused)
	}
	verified, err := committee.VerifyBatchBase64ForRealm(selfPkgPath, encoded, maxPublishAgeSec, maxFutureSkewSec)
	if err != nil {
		panic(err)
	}
	return applyBatchLocked(cur, verified, false)
}

// ForceSyncBatchBase64 lets Admin recover stale feeds beyond deviation ceiling while preserving quorum crypto checks.
func ForceSyncBatchBase64(cur realm, encoded string) (int, int) {
	assertAdmin(cur)
	if globalPaused {
		panic(ErrPaused)
	}
	verified, err := committee.VerifyBatchBase64ForRealm(selfPkgPath, encoded, maxPublishAgeSec, maxFutureSkewSec)
	if err != nil {
		panic(err)
	}
	return applyBatchLocked(cur, verified, true)
}

// VerifyPull performs pure stateless verification of a single-feed binary Merkle inclusion proof.
func VerifyPull(raw []byte) (types_v2.PriceData, error) {
	if globalPaused {
		return types_v2.PriceData{}, ErrPaused
	}
	verified, err := committee.VerifyPullForRealm(selfPkgPath, raw, maxPublishAgeSec, maxFutureSkewSec)
	if err != nil {
		return types_v2.PriceData{}, err
	}
	return verifiedPullToPriceData(verified)
}

// VerifyPullBase64 performs pure stateless verification of a single-feed Base64 Merkle inclusion proof.
func VerifyPullBase64(encoded string) (types_v2.PriceData, error) {
	if globalPaused {
		return types_v2.PriceData{}, ErrPaused
	}
	verified, err := committee.VerifyPullBase64ForRealm(selfPkgPath, encoded, maxPublishAgeSec, maxFutureSkewSec)
	if err != nil {
		return types_v2.PriceData{}, err
	}
	return verifiedPullToPriceData(verified)
}

func verifiedPullToPriceData(verified verifier_v3.VerifiedPullFeed) (types_v2.PriceData, error) {
	fs, ok := feedsByID[verified.Leaf.FeedID]
	if !ok {
		return types_v2.PriceData{}, ErrFeedNotFound
	}
	if fs.config.Paused {
		return types_v2.PriceData{}, ErrFeedPaused
	}
	if verified.Leaf.Price == 0 {
		return types_v2.PriceData{}, ErrInvalidPrice
	}
	if verified.Leaf.Decimals != fs.config.Decimals {
		return types_v2.PriceData{}, ErrDecimalsMismatch
	}
	return types_v2.PriceData{
		FeedID:      fs.config.FeedID,
		Price:       verified.Leaf.Price,
		Decimals:    fs.config.Decimals,
		Timestamp:   verified.Meta.Timestamp,
		BlockHeight: runtime.ChainHeight(),
		RoundID:     0,
		SignerCount: verified.Meta.SignerCount,
	}, nil
}

// VerifyAndUpdatePullBase64 atomically verifies a single-feed proof, updates cache if newer, and returns PriceData without panicking on same-block replay.
func VerifyAndUpdatePullBase64(cur realm, encoded string, minTs, maxAgeSec int64) (types_v2.PriceData, error) {
	if globalPaused {
		return types_v2.PriceData{}, ErrPaused
	}
	ageLimit := maxPublishAgeSec
	if maxAgeSec > 0 {
		ageLimit = maxAgeSec
	}
	verified, err := committee.VerifyPullBase64ForRealm(selfPkgPath, encoded, ageLimit, maxFutureSkewSec)
	if err != nil {
		return types_v2.PriceData{}, err
	}
	if minTs > 0 && verified.Meta.Timestamp < minTs {
		return types_v2.PriceData{}, ErrStalePrice
	}
	fs, ok := feedsByID[verified.Leaf.FeedID]
	if !ok {
		return types_v2.PriceData{}, ErrFeedNotFound
	}
	now := time.Now().Unix()
	pd, err := commitLeafLocked(fs, verified.Leaf, verified.Meta, now, false)
	if err == nil {
		settleEscrowIfEnabled(cur, cur.Previous().Address(), verified.Meta)
		chain.Emit(
			"OracleV3PullCached",
			"feed_id", fs.config.FeedID,
			"round_id", strconv.FormatUint(pd.RoundID, 10),
			"price", strconv.FormatUint(pd.Price, 10),
		)
		return pd, nil
	}
	if err == ErrReplayTimestamp {
		return types_v2.PriceData{
			FeedID:      fs.config.FeedID,
			Price:       verified.Leaf.Price,
			Decimals:    fs.config.Decimals,
			Timestamp:   verified.Meta.Timestamp,
			BlockHeight: runtime.ChainHeight(),
			RoundID:     0,
			SignerCount: verified.Meta.SignerCount,
		}, nil
	}
	return types_v2.PriceData{}, err
}

// --- Read-Only Queries ---

func Admin() address {
	return admin
}

func Guardian() address {
	return guardian
}

func SelfPkgPath() string {
	return selfPkgPath
}

func EffectiveMaxDeviationBps(feedName string, now int64) (uint64, error) {
	fs, ok := feedsByName[feedName]
	if !ok {
		return 0, ErrFeedNotFound
	}
	return effectiveMaxDevLocked(fs, now), nil
}

func FeedIDByName(feedName string) (uint16, bool) {
	fs, ok := feedsByName[feedName]
	if !ok {
		return 0, false
	}
	return fs.numericID, true
}

func FeedNameByID(numericID uint16) (string, bool) {
	fs, ok := feedsByID[numericID]
	if !ok {
		return "", false
	}
	return fs.config.FeedID, true
}

func ListFeeds() []string {
	out := make([]string, 0, len(feedsByName))
	for id := range feedsByName {
		out = append(out, id)
	}
	sort.Strings(out)
	return out
}

func GetLatestPrice(feedName string) (types_v2.PriceData, error) {
	fs, ok := feedsByName[feedName]
	if !ok {
		return types_v2.PriceData{}, ErrFeedNotFound
	}
	pd, ok := fs.history.Latest()
	if !ok {
		return types_v2.PriceData{}, ErrNoPriceData
	}
	return pd, nil
}

func GetLatestPriceByID(numericID uint16) (types_v2.PriceData, error) {
	fs, ok := feedsByID[numericID]
	if !ok {
		return types_v2.PriceData{}, ErrFeedNotFound
	}
	pd, ok := fs.history.Latest()
	if !ok {
		return types_v2.PriceData{}, ErrNoPriceData
	}
	return pd, nil
}

func GetPriceStrict(feedName string, maxAgeSec int64) (types_v2.PriceData, error) {
	if globalPaused {
		return types_v2.PriceData{}, ErrPaused
	}
	fs, ok := feedsByName[feedName]
	if !ok {
		return types_v2.PriceData{}, ErrFeedNotFound
	}
	if fs.config.Paused {
		return types_v2.PriceData{}, ErrFeedPaused
	}
	pd, ok := fs.history.Latest()
	if !ok {
		return types_v2.PriceData{}, ErrNoPriceData
	}
	limit := maxAgeSec
	if limit <= 0 {
		limit = fs.config.HeartbeatSec
	}
	if time.Now().Unix()-pd.Timestamp > limit {
		return types_v2.PriceData{}, ErrStalePrice
	}
	return pd, nil
}

func GetPriceNormalized(feedName string, maxAgeSec int64, targetDecimals uint8) (types_v2.PriceData, error) {
	pd, err := GetPriceStrict(feedName, maxAgeSec)
	if err != nil {
		return types_v2.PriceData{}, err
	}
	scaled, ok := types_v2.ScalePrice(pd.Price, pd.Decimals, targetDecimals)
	if !ok {
		return types_v2.PriceData{}, ErrPriceOverflow
	}
	pd.Price = scaled
	pd.Decimals = targetDecimals
	return pd, nil
}

func GetRound(feedName string, roundID uint64) (types_v2.PriceData, error) {
	fs, ok := feedsByName[feedName]
	if !ok {
		return types_v2.PriceData{}, ErrFeedNotFound
	}
	pd, ok := fs.history.GetByRound(roundID)
	if !ok {
		return types_v2.PriceData{}, ErrRoundNotFound
	}
	return pd, nil
}

func GetTWAP(feedName string, windowSec int64) (uint64, error) {
	fs, ok := feedsByName[feedName]
	if !ok {
		return 0, ErrFeedNotFound
	}
	return fs.history.ComputeTWAP(windowSec, time.Now().Unix())
}

func GetTWAPStrict(feedName string, windowSec, maxAgeSec int64, minSamples int) (uint64, error) {
	if globalPaused {
		return 0, ErrPaused
	}
	fs, ok := feedsByName[feedName]
	if !ok {
		return 0, ErrFeedNotFound
	}
	if fs.config.Paused {
		return 0, ErrFeedPaused
	}
	latest, ok := fs.history.Latest()
	if !ok {
		return 0, ErrNoPriceData
	}
	limit := maxAgeSec
	if limit <= 0 {
		limit = fs.config.HeartbeatSec
	}
	now := time.Now().Unix()
	if now-latest.Timestamp > limit {
		return 0, ErrStalePrice
	}
	if minSamples <= 0 {
		minSamples = 2
	}
	avg, samples, err := fs.history.ComputeTWAPWithCount(windowSec, now)
	if err != nil {
		return 0, err
	}
	if samples < minSamples {
		return 0, ErrInsufficientSamples
	}
	return avg, nil
}
