package oracle_v2

import (
	"chain"
	"chain/runtime"
	"errors"
	"sort"
	"strconv"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/ringbuf_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/verifier_v2"
)

const (
	MaxFeedIDLen               = 64
	MaxHistoryCap              = 256
	MaxDeviationHardCapBps     = uint64(5000)
	DefaultDeviationCeilingBps = uint64(3000)
	DefaultInitialAdmin        = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
)

var (
	ErrUnauthorized       = errors.New("astrooracle_v2: unauthorized caller")
	ErrInvalidAddress     = errors.New("astrooracle_v2: invalid address")
	ErrPaused             = errors.New("astrooracle_v2: oracle is paused")
	ErrFeedPaused         = errors.New("astrooracle_v2: feed is paused")
	ErrFeedExists         = errors.New("astrooracle_v2: feed already registered")
	ErrFeedNotFound       = errors.New("astrooracle_v2: feed not found")
	ErrInvalidFeedConfig  = errors.New("astrooracle_v2: invalid feed configuration")
	ErrInvalidMaxSpread   = errors.New("astrooracle_v2: maxSpreadSec must be positive")
	ErrNoPriceData        = errors.New("astrooracle_v2: no price available")
	ErrStalePrice         = errors.New("astrooracle_v2: price exceeds max allowed age")
	ErrReplayTimestamp    = errors.New("astrooracle_v2: observation timestamp not newer than prior commit")
	ErrCircuitBreaker     = errors.New("astrooracle_v2: price jump exceeds effective max deviation")
	ErrTWAPDivergence     = errors.New("astrooracle_v2: price diverges from on-chain TWAP bound")
	ErrRoundNotFound      = errors.New("astrooracle_v2: round not found in ring buffer")
	ErrNoPendingAdmin     = errors.New("astrooracle_v2: no pending admin handover")
	ErrInsufficientSamples = errors.New("astrooracle_v2: insufficient samples in twap window")
	ErrPriceOverflow      = errors.New("astrooracle_v2: scaled price overflows uint64")
)

type feedState struct {
	config       types_v2.FeedConfig
	history      *ringbuf_v2.RingBuffer
	lastRoundID  uint64
	lastSignerTs map[string]int64
}

var (
	selfPkgPath  string
	admin        address
	pendingAdmin address
	guardian     address
	globalPaused bool
	feeds        map[string]*feedState
	signers      *verifier_v2.SignerSet
	twapBindings map[string]*twapBinding
)

func init(cur realm) {
	selfPkgPath = cur.PkgPath()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	guardian = deployer
	feeds = make(map[string]*feedState)
	signers = verifier_v2.NewSignerSet(1)
	twapBindings = make(map[string]*twapBinding)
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

// TransferAdmin transfers full administrative authority directly to a valid address.
func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	if !newAdmin.IsValid() {
		panic(ErrInvalidAddress)
	}
	prev := admin
	admin = newAdmin
	pendingAdmin = ""
	chain.Emit("AdminTransferred", "from", prev.String(), "to", newAdmin.String())
}

// ProposeAdmin starts a safe two-step admin handover to a multisig, DAO, or cold wallet.
func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() {
		panic(ErrInvalidAddress)
	}
	pendingAdmin = candidate
	chain.Emit("AdminProposed", "current", admin.String(), "pending", candidate.String())
}

// AcceptAdmin completes a two-step admin handover; must be called by the proposed pending admin.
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

// CancelPendingAdmin clears any active two-step admin handover proposal.
func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = ""
	chain.Emit("AdminProposalCancelled", "by", admin.String())
}

// SetGuardian updates the emergency-pause guardian address.
func SetGuardian(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic(ErrInvalidAddress)
	}
	prev := guardian
	guardian = addr
	chain.Emit("GuardianUpdated", "from", prev.String(), "to", addr.String())
}

// EmergencyPause allows either Guardian or Admin to halt all oracle updates, verifications, and strict reads.
func EmergencyPause(cur realm) {
	assertAdminOrGuardian(cur)
	globalPaused = true
	chain.Emit("EmergencyPaused", "by", cur.Previous().Address().String())
}

// EmergencyPauseFeed allows either Guardian or Admin to pause a specific feed.
func EmergencyPauseFeed(cur realm, feedID string) {
	assertAdminOrGuardian(cur)
	fs, ok := feeds[feedID]
	if !ok {
		panic(ErrFeedNotFound)
	}
	fs.config.Paused = true
	chain.Emit("FeedPaused", "feed_id", feedID, "by", cur.Previous().Address().String())
}

// SetPaused allows Admin only to pause or unpause the oracle globally.
func SetPaused(cur realm, paused bool) {
	assertAdmin(cur)
	globalPaused = paused
	chain.Emit("GlobalPauseSet", "paused", strconv.FormatBool(paused))
}

// SetFeedPaused allows Admin only to pause or unpause a specific feed.
func SetFeedPaused(cur realm, feedID string, paused bool) {
	assertAdmin(cur)
	fs, ok := feeds[feedID]
	if !ok {
		panic(ErrFeedNotFound)
	}
	fs.config.Paused = paused
	chain.Emit("FeedPauseSet", "feed_id", feedID, "paused", strconv.FormatBool(paused))
}

// --- Signer Set Management ---

// AddSigner registers an authorized Ed25519 signer public key.
func AddSigner(cur realm, pubKeyHex, label string) {
	assertAdmin(cur)
	if err := signers.AddSigner(pubKeyHex, label); err != nil {
		panic(err)
	}
	chain.Emit("SignerAdded", "pubkey", types_v2.NormalizeHex(pubKeyHex), "label", label)
}

// RemoveSigner removes an authorized signer without breaking active quorum invariants.
func RemoveSigner(cur realm, pubKeyHex string) {
	assertAdmin(cur)
	if err := signers.RemoveSigner(pubKeyHex); err != nil {
		panic(err)
	}
	chain.Emit("SignerRemoved", "pubkey", types_v2.NormalizeHex(pubKeyHex))
}

// SetThreshold updates the M-of-N signer quorum requirement.
func SetThreshold(cur realm, threshold int) {
	assertAdmin(cur)
	if err := signers.SetThreshold(threshold); err != nil {
		panic(err)
	}
	chain.Emit("ThresholdUpdated", "threshold", strconv.Itoa(threshold))
}

// --- Feed Registry ---

func validateFeedBounds(
	heartbeatSec int64,
	maxDeviationBps, maxDeviationCeilingBps, deviationStepBpsPerHr uint64,
	maxPublishAgeSec, maxFutureSkewSec, maxSpreadSec int64,
) error {
	if maxSpreadSec <= 0 {
		return ErrInvalidMaxSpread
	}
	if heartbeatSec <= 0 || maxPublishAgeSec <= 0 || maxFutureSkewSec < 0 {
		return ErrInvalidFeedConfig
	}
	if maxDeviationBps > MaxDeviationHardCapBps || maxDeviationCeilingBps > MaxDeviationHardCapBps {
		return ErrInvalidFeedConfig
	}
	if maxDeviationBps > 0 && maxDeviationCeilingBps > 0 && maxDeviationCeilingBps < maxDeviationBps {
		return ErrInvalidFeedConfig
	}
	_ = deviationStepBpsPerHr
	return nil
}

// RegisterFeed registers a new price feed with bounded ring-buffer storage and time-scaled deviation guard.
func RegisterFeed(
	cur realm,
	feedID string,
	decimals uint8,
	heartbeatSec int64,
	maxDeviationBps uint64,
	maxDeviationCeilingBps uint64,
	deviationStepBpsPerHr uint64,
	maxPublishAgeSec int64,
	maxFutureSkewSec int64,
	maxSpreadSec int64,
	historyCap int,
) {
	assertAdmin(cur)
	if feedID == "" || len(feedID) > MaxFeedIDLen || historyCap > MaxHistoryCap {
		panic(ErrInvalidFeedConfig)
	}
	if err := validateFeedBounds(
		heartbeatSec,
		maxDeviationBps,
		maxDeviationCeilingBps,
		deviationStepBpsPerHr,
		maxPublishAgeSec,
		maxFutureSkewSec,
		maxSpreadSec,
	); err != nil {
		panic(err)
	}
	if _, exists := feeds[feedID]; exists {
		panic(ErrFeedExists)
	}
	if historyCap <= 0 {
		historyCap = 32
	}
	cfg := types_v2.FeedConfig{
		FeedID:                 feedID,
		Decimals:               decimals,
		HeartbeatSec:           heartbeatSec,
		MaxDeviationBps:        maxDeviationBps,
		MaxDeviationCeilingBps: maxDeviationCeilingBps,
		DeviationStepBpsPerHr:  deviationStepBpsPerHr,
		MaxPublishAgeSec:       maxPublishAgeSec,
		MaxFutureSkewSec:       maxFutureSkewSec,
		MaxTimestampSpreadSec:  maxSpreadSec,
		HistoryCap:             historyCap,
		Paused:                 false,
	}
	feeds[feedID] = &feedState{
		config:       cfg,
		history:      ringbuf_v2.New(historyCap),
		lastRoundID:  0,
		lastSignerTs: make(map[string]int64),
	}
	chain.Emit("FeedRegistered", "feed_id", feedID, "history_cap", strconv.Itoa(historyCap))
}

// UpdateFeedConfig updates mutable operational bounds for an existing feed.
func UpdateFeedConfig(
	cur realm,
	feedID string,
	heartbeatSec int64,
	maxDeviationBps uint64,
	maxDeviationCeilingBps uint64,
	deviationStepBpsPerHr uint64,
	maxPublishAgeSec int64,
	maxFutureSkewSec int64,
	maxSpreadSec int64,
) {
	assertAdmin(cur)
	fs, ok := feeds[feedID]
	if !ok {
		panic(ErrFeedNotFound)
	}
	if err := validateFeedBounds(
		heartbeatSec,
		maxDeviationBps,
		maxDeviationCeilingBps,
		deviationStepBpsPerHr,
		maxPublishAgeSec,
		maxFutureSkewSec,
		maxSpreadSec,
	); err != nil {
		panic(err)
	}
	fs.config.HeartbeatSec = heartbeatSec
	fs.config.MaxDeviationBps = maxDeviationBps
	fs.config.MaxDeviationCeilingBps = maxDeviationCeilingBps
	fs.config.DeviationStepBpsPerHr = deviationStepBpsPerHr
	fs.config.MaxPublishAgeSec = maxPublishAgeSec
	fs.config.MaxFutureSkewSec = maxFutureSkewSec
	fs.config.MaxTimestampSpreadSec = maxSpreadSec
	chain.Emit("FeedConfigUpdated", "feed_id", feedID)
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

// EffectiveMaxDeviationBps returns the current time-scaled deviation cap (in bps) at Unix timestamp now.
func EffectiveMaxDeviationBps(feedID string, now int64) (uint64, error) {
	fs, ok := feeds[feedID]
	if !ok {
		return 0, ErrFeedNotFound
	}
	return effectiveMaxDevLocked(fs, now), nil
}

func commitVerified(fs *feedState, verified verifier_v2.VerifiedBatch, now int64, bypassDeviation bool) (types_v2.PriceData, error) {
	for _, o := range verified.Observations {
		if prevTs, seen := fs.lastSignerTs[o.PubKeyHex]; seen && o.Timestamp <= prevTs {
			return types_v2.PriceData{}, ErrReplayTimestamp
		}
	}

	if latest, hasLatest := fs.history.Latest(); hasLatest {
		if verified.MedianTimestamp <= latest.Timestamp {
			return types_v2.PriceData{}, ErrReplayTimestamp
		}
		if !bypassDeviation {
			effMax := effectiveMaxDevLocked(fs, now)
			if effMax > 0 && types_v2.DeviationBps(latest.Price, verified.MedianPrice) > effMax {
				return types_v2.PriceData{}, ErrCircuitBreaker
			}
		}
	}

	if !bypassDeviation {
		if err := checkTWAPSanity(fs.config.FeedID, verified.MedianPrice); err != nil {
			return types_v2.PriceData{}, err
		}
	}

	fs.lastRoundID++
	pd := types_v2.PriceData{
		FeedID:      fs.config.FeedID,
		Price:       verified.MedianPrice,
		Decimals:    fs.config.Decimals,
		Timestamp:   verified.MedianTimestamp,
		BlockHeight: runtime.ChainHeight(),
		RoundID:     fs.lastRoundID,
		SignerCount: verified.SignerCount,
	}
	fs.history.Push(pd)

	for _, o := range verified.Observations {
		fs.lastSignerTs[o.PubKeyHex] = o.Timestamp
	}

	evName := "PriceUpdated"
	if bypassDeviation {
		evName = "PriceForceSynced"
	}
	chain.Emit(
		evName,
		"feed_id", fs.config.FeedID,
		"round_id", strconv.FormatUint(pd.RoundID, 10),
		"price", strconv.FormatUint(pd.Price, 10),
		"timestamp", strconv.FormatInt(pd.Timestamp, 10),
		"signers", strconv.Itoa(pd.SignerCount),
	)
	return pd, nil
}

// --- Permissionless Pull, Push & Stateless Verification ---

// UpdatePrice verifies M-of-N signed observations, enforces per-signer anti-replay/circuit-breaker/TWAP guards, and records a round.
func UpdatePrice(cur realm, feedID string, obs []types_v2.SignedObservation) (types_v2.PriceData, error) {
	_ = cur
	if globalPaused {
		return types_v2.PriceData{}, ErrPaused
	}
	fs, ok := feeds[feedID]
	if !ok {
		return types_v2.PriceData{}, ErrFeedNotFound
	}
	if fs.config.Paused {
		return types_v2.PriceData{}, ErrFeedPaused
	}

	now := time.Now().Unix()
	verified, err := signers.VerifyAndAggregate(
		runtime.ChainID(),
		selfPkgPath,
		feedID,
		fs.config.Decimals,
		obs,
		now,
		fs.config.MaxPublishAgeSec,
		fs.config.MaxFutureSkewSec,
		fs.config.MaxTimestampSpreadSec,
	)
	if err != nil {
		return types_v2.PriceData{}, err
	}

	return commitVerified(fs, verified, now, false)
}

// UpdatePricePacked is the MsgCall-friendly Pull/Push entrypoint; panics on error for atomic rollback.
func UpdatePricePacked(cur realm, feedID, packedObs string) uint64 {
	obs, err := types_v2.ParsePackedObservations(packedObs)
	if err != nil {
		panic(err)
	}
	pd, err := UpdatePrice(cur, feedID, obs)
	if err != nil {
		panic(err)
	}
	return pd.RoundID
}

// ForceSyncPricePacked lets Admin recover a feed after prolonged downtime by bypassing deviation/TWAP guards while still verifying fresh M-of-N signatures and per-signer anti-replay.
func ForceSyncPricePacked(cur realm, feedID, packedObs string) uint64 {
	assertAdmin(cur)
	if globalPaused {
		panic(ErrPaused)
	}
	fs, ok := feeds[feedID]
	if !ok {
		panic(ErrFeedNotFound)
	}
	if fs.config.Paused {
		panic(ErrFeedPaused)
	}
	obs, err := types_v2.ParsePackedObservations(packedObs)
	if err != nil {
		panic(err)
	}
	now := time.Now().Unix()
	verified, err := signers.VerifyAndAggregate(
		runtime.ChainID(),
		selfPkgPath,
		feedID,
		fs.config.Decimals,
		obs,
		now,
		fs.config.MaxPublishAgeSec,
		fs.config.MaxFutureSkewSec,
		fs.config.MaxTimestampSpreadSec,
	)
	if err != nil {
		panic(err)
	}
	pd, err := commitVerified(fs, verified, now, true)
	if err != nil {
		panic(err)
	}
	return pd.RoundID
}

// UpdatePricesBatchPacked updates multiple feeds atomically in a single transaction.
func UpdatePricesBatchPacked(cur realm, packedBatch string) int {
	updates, err := types_v2.ParsePackedBatch(packedBatch)
	if err != nil {
		panic(err)
	}
	for _, u := range updates {
		if _, err := UpdatePrice(cur, u.FeedID, u.Observations); err != nil {
			panic(err)
		}
	}
	return len(updates)
}

// UpdatePricesBatchPackedBestEffort processes each feed independently so one halted/replayed feed does not revert valid feeds in the batch.
func UpdatePricesBatchPackedBestEffort(cur realm, packedBatch string) (int, int) {
	updates, err := types_v2.ParsePackedBatch(packedBatch)
	if err != nil {
		panic(err)
	}
	updated := 0
	skipped := 0
	for _, u := range updates {
		if _, err := UpdatePrice(cur, u.FeedID, u.Observations); err != nil {
			skipped++
			chain.Emit("FeedUpdateSkipped", "feed_id", u.FeedID, "reason", err.Error())
			continue
		}
		updated++
	}
	return updated, skipped
}

// VerifyPrice verifies M-of-N signed observations statelessly without mutating oracle storage or failing on same-block replay.
func VerifyPrice(feedID string, obs []types_v2.SignedObservation) (types_v2.PriceData, error) {
	if globalPaused {
		return types_v2.PriceData{}, ErrPaused
	}
	fs, ok := feeds[feedID]
	if !ok {
		return types_v2.PriceData{}, ErrFeedNotFound
	}
	if fs.config.Paused {
		return types_v2.PriceData{}, ErrFeedPaused
	}

	now := time.Now().Unix()
	verified, err := signers.VerifyAndAggregate(
		runtime.ChainID(),
		selfPkgPath,
		feedID,
		fs.config.Decimals,
		obs,
		now,
		fs.config.MaxPublishAgeSec,
		fs.config.MaxFutureSkewSec,
		fs.config.MaxTimestampSpreadSec,
	)
	if err != nil {
		return types_v2.PriceData{}, err
	}

	return types_v2.PriceData{
		FeedID:      feedID,
		Price:       verified.MedianPrice,
		Decimals:    fs.config.Decimals,
		Timestamp:   verified.MedianTimestamp,
		BlockHeight: runtime.ChainHeight(),
		RoundID:     0,
		SignerCount: verified.SignerCount,
	}, nil
}

// VerifyPricePacked parses packedObs and verifies it statelessly against active quorum signers.
func VerifyPricePacked(feedID, packedObs string) (types_v2.PriceData, error) {
	obs, err := types_v2.ParsePackedObservations(packedObs)
	if err != nil {
		return types_v2.PriceData{}, err
	}
	return VerifyPrice(feedID, obs)
}

// VerifyAndUpdateIfNewer verifies packedObs (with optional minTimestamp & maxAgeSec), updates the ring buffer best-effort when strictly newer, and never returns ErrReplayTimestamp on concurrent same-tick calls.
func VerifyAndUpdateIfNewer(
	cur realm,
	feedID, packedObs string,
	minTimestamp, maxAgeSec int64,
) (types_v2.PriceData, error) {
	_ = cur
	if globalPaused {
		return types_v2.PriceData{}, ErrPaused
	}
	fs, ok := feeds[feedID]
	if !ok {
		return types_v2.PriceData{}, ErrFeedNotFound
	}
	if fs.config.Paused {
		return types_v2.PriceData{}, ErrFeedPaused
	}

	obs, err := types_v2.ParsePackedObservations(packedObs)
	if err != nil {
		return types_v2.PriceData{}, err
	}

	ageLimit := fs.config.MaxPublishAgeSec
	if maxAgeSec > 0 {
		ageLimit = maxAgeSec
	}

	now := time.Now().Unix()
	verified, err := signers.VerifyAndAggregate(
		runtime.ChainID(),
		selfPkgPath,
		feedID,
		fs.config.Decimals,
		obs,
		now,
		ageLimit,
		fs.config.MaxFutureSkewSec,
		fs.config.MaxTimestampSpreadSec,
	)
	if err != nil {
		return types_v2.PriceData{}, err
	}
	if minTimestamp > 0 && verified.MedianTimestamp < minTimestamp {
		return types_v2.PriceData{}, ErrStalePrice
	}

	pd, err := commitVerified(fs, verified, now, false)
	if err == nil {
		return pd, nil
	}
	if err == ErrReplayTimestamp {
		return types_v2.PriceData{
			FeedID:      feedID,
			Price:       verified.MedianPrice,
			Decimals:    fs.config.Decimals,
			Timestamp:   verified.MedianTimestamp,
			BlockHeight: runtime.ChainHeight(),
			RoundID:     0,
			SignerCount: verified.SignerCount,
		}, nil
	}
	return types_v2.PriceData{}, err
}

// --- Read-Only Query API ---

// GetLatestPrice returns the latest recorded PriceData for feedID without enforcing staleness.
func GetLatestPrice(feedID string) (types_v2.PriceData, error) {
	fs, ok := feeds[feedID]
	if !ok {
		return types_v2.PriceData{}, ErrFeedNotFound
	}
	pd, ok := fs.history.Latest()
	if !ok {
		return types_v2.PriceData{}, ErrNoPriceData
	}
	return pd, nil
}

// GetPriceStrict enforces active status and freshness (uses feed HeartbeatSec if maxAgeSec <= 0).
func GetPriceStrict(feedID string, maxAgeSec int64) (types_v2.PriceData, error) {
	if globalPaused {
		return types_v2.PriceData{}, ErrPaused
	}
	fs, ok := feeds[feedID]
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
	now := time.Now().Unix()
	if now-pd.Timestamp > limit {
		return types_v2.PriceData{}, ErrStalePrice
	}
	return pd, nil
}

// GetPriceNormalized enforces GetPriceStrict and scales price to targetDecimals safely.
func GetPriceNormalized(feedID string, maxAgeSec int64, targetDecimals uint8) (types_v2.PriceData, error) {
	pd, err := GetPriceStrict(feedID, maxAgeSec)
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

// GetRound retrieves a historical round still retained inside the feed's ring buffer.
func GetRound(feedID string, roundID uint64) (types_v2.PriceData, error) {
	fs, ok := feeds[feedID]
	if !ok {
		return types_v2.PriceData{}, ErrFeedNotFound
	}
	pd, ok := fs.history.GetByRound(roundID)
	if !ok {
		return types_v2.PriceData{}, ErrRoundNotFound
	}
	return pd, nil
}

// GetTWAP computes the on-chain time-weighted average price over windowSec from the feed's ring buffer.
func GetTWAP(feedID string, windowSec int64) (uint64, error) {
	fs, ok := feeds[feedID]
	if !ok {
		return 0, ErrFeedNotFound
	}
	return fs.history.ComputeTWAP(windowSec, time.Now().Unix())
}

// GetTWAPStrict enforces active state, latest sample freshness, and minimum contributing sample count.
func GetTWAPStrict(feedID string, windowSec, maxAgeSec int64, minSamples int) (uint64, error) {
	if globalPaused {
		return 0, ErrPaused
	}
	fs, ok := feeds[feedID]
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

// GetFeedConfig returns a copy of the registered FeedConfig.
func GetFeedConfig(feedID string) (types_v2.FeedConfig, error) {
	fs, ok := feeds[feedID]
	if !ok {
		return types_v2.FeedConfig{}, ErrFeedNotFound
	}
	return fs.config, nil
}

// ListFeeds returns all registered feed IDs in sorted order.
func ListFeeds() []string {
	keys := make([]string, 0, len(feeds))
	for k := range feeds {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}

// ListSigners returns all authorized Ed25519 signers.
func ListSigners() []verifier_v2.SignerInfo {
	return signers.List()
}

// GetThreshold returns the active M-of-N signer quorum threshold.
func GetThreshold() int {
	return signers.Threshold()
}

// IsPaused reports the global pause status.
func IsPaused() bool {
	return globalPaused
}

// Admin returns the current Admin address.
func Admin() address {
	return admin
}

// PendingAdmin returns the pending two-step Admin candidate address, or empty if none.
func PendingAdmin() address {
	return pendingAdmin
}

// Guardian returns the current emergency Guardian address.
func Guardian() address {
	return guardian
}
