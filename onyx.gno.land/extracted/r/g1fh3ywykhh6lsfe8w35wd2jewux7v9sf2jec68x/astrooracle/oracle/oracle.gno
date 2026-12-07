package oracle

import (
	"chain"
	"chain/runtime"
	"errors"
	"sort"
	"strconv"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/ringbuf"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/verifier"
)

var (
	ErrUnauthorized       = errors.New("astrooracle: unauthorized caller")
	ErrInvalidAddress     = errors.New("astrooracle: invalid address")
	ErrPaused             = errors.New("astrooracle: oracle is paused")
	ErrFeedPaused         = errors.New("astrooracle: feed is paused")
	ErrFeedExists         = errors.New("astrooracle: feed already registered")
	ErrFeedNotFound       = errors.New("astrooracle: feed not found")
	ErrInvalidFeedConfig  = errors.New("astrooracle: invalid feed configuration")
	ErrNoPriceData        = errors.New("astrooracle: no price available")
	ErrStalePrice         = errors.New("astrooracle: price exceeds max allowed age")
	ErrReplayTimestamp    = errors.New("astrooracle: observation timestamp not newer than latest round")
	ErrCircuitBreaker     = errors.New("astrooracle: price jump exceeds max deviation circuit breaker")
	ErrTWAPDivergence     = errors.New("astrooracle: price diverges from on-chain TWAP bound")
	ErrRoundNotFound      = errors.New("astrooracle: round not found in ring buffer")
)

type feedState struct {
	config      types.FeedConfig
	history     *ringbuf.RingBuffer
	lastRoundID uint64
}

var (
	admin        address
	guardian     address
	globalPaused bool
	feeds        map[string]*feedState
	signers      *verifier.SignerSet
	twapBindings map[string]*twapBinding
)

func init(cur realm) {
	deployer := cur.Previous().Address()
	if deployer.IsValid() {
		admin = deployer
		guardian = deployer
	}
	feeds = make(map[string]*feedState)
	signers = verifier.NewSignerSet(1)
	twapBindings = make(map[string]*twapBinding)
}

// BootstrapAdmin initializes admin/guardian once if init(cur) ran without a valid deployer
// (for example, when imported as a dependency in cross-realm gno tests). Locked permanently once set.
func BootstrapAdmin(cur realm) {
	if admin != "" {
		panic(ErrUnauthorized)
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic(ErrInvalidAddress)
	}
	admin = caller
	guardian = caller
	chain.Emit("AdminBootstrapped", "admin", caller.String())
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

// TransferAdmin transfers full administrative authority to a valid address.
func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	if !newAdmin.IsValid() {
		panic(ErrInvalidAddress)
	}
	prev := admin
	admin = newAdmin
	chain.Emit("AdminTransferred", "from", prev.String(), "to", newAdmin.String())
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

// EmergencyPause allows either Guardian or Admin to halt all oracle updates and strict reads.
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
	chain.Emit("SignerAdded", "pubkey", types.NormalizeHex(pubKeyHex), "label", label)
}

// RemoveSigner removes an authorized signer without breaking active quorum invariants.
func RemoveSigner(cur realm, pubKeyHex string) {
	assertAdmin(cur)
	if err := signers.RemoveSigner(pubKeyHex); err != nil {
		panic(err)
	}
	chain.Emit("SignerRemoved", "pubkey", types.NormalizeHex(pubKeyHex))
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

// RegisterFeed registers a new price feed with bounded ring-buffer storage.
func RegisterFeed(
	cur realm,
	feedID string,
	decimals uint8,
	heartbeatSec int64,
	maxDeviationBps uint64,
	maxPublishAgeSec int64,
	maxFutureSkewSec int64,
	maxSpreadSec int64,
	historyCap int,
) {
	assertAdmin(cur)
	if feedID == "" || heartbeatSec <= 0 || maxPublishAgeSec <= 0 || maxFutureSkewSec < 0 || maxSpreadSec < 0 {
		panic(ErrInvalidFeedConfig)
	}
	if _, exists := feeds[feedID]; exists {
		panic(ErrFeedExists)
	}
	if historyCap <= 0 {
		historyCap = 32
	}
	cfg := types.FeedConfig{
		FeedID:                feedID,
		Decimals:              decimals,
		HeartbeatSec:          heartbeatSec,
		MaxDeviationBps:       maxDeviationBps,
		MaxPublishAgeSec:      maxPublishAgeSec,
		MaxFutureSkewSec:      maxFutureSkewSec,
		MaxTimestampSpreadSec: maxSpreadSec,
		HistoryCap:            historyCap,
		Paused:                false,
	}
	feeds[feedID] = &feedState{
		config:      cfg,
		history:     ringbuf.New(historyCap),
		lastRoundID: 0,
	}
	chain.Emit("FeedRegistered", "feed_id", feedID, "history_cap", strconv.Itoa(historyCap))
}

// UpdateFeedConfig updates mutable operational bounds for an existing feed.
func UpdateFeedConfig(
	cur realm,
	feedID string,
	heartbeatSec int64,
	maxDeviationBps uint64,
	maxPublishAgeSec int64,
	maxFutureSkewSec int64,
	maxSpreadSec int64,
) {
	assertAdmin(cur)
	fs, ok := feeds[feedID]
	if !ok {
		panic(ErrFeedNotFound)
	}
	if heartbeatSec <= 0 || maxPublishAgeSec <= 0 || maxFutureSkewSec < 0 || maxSpreadSec < 0 {
		panic(ErrInvalidFeedConfig)
	}
	fs.config.HeartbeatSec = heartbeatSec
	fs.config.MaxDeviationBps = maxDeviationBps
	fs.config.MaxPublishAgeSec = maxPublishAgeSec
	fs.config.MaxFutureSkewSec = maxFutureSkewSec
	fs.config.MaxTimestampSpreadSec = maxSpreadSec
	chain.Emit("FeedConfigUpdated", "feed_id", feedID)
}

// --- Permissionless Pull & Push Updates ---

// UpdatePrice verifies M-of-N signed observations, enforces anti-replay/circuit-breaker/TWAP guards, and records a round.
func UpdatePrice(cur realm, feedID string, obs []types.SignedObservation) (types.PriceData, error) {
	if globalPaused {
		return types.PriceData{}, ErrPaused
	}
	fs, ok := feeds[feedID]
	if !ok {
		return types.PriceData{}, ErrFeedNotFound
	}
	if fs.config.Paused {
		return types.PriceData{}, ErrFeedPaused
	}

	now := time.Now().Unix()
	verified, err := signers.VerifyAndAggregate(
		runtime.ChainID(),
		cur.PkgPath(),
		feedID,
		fs.config.Decimals,
		obs,
		now,
		fs.config.MaxPublishAgeSec,
		fs.config.MaxFutureSkewSec,
		fs.config.MaxTimestampSpreadSec,
	)
	if err != nil {
		return types.PriceData{}, err
	}

	if latest, hasLatest := fs.history.Latest(); hasLatest {
		if verified.MinTimestamp <= latest.Timestamp {
			return types.PriceData{}, ErrReplayTimestamp
		}
		if fs.config.MaxDeviationBps > 0 {
			dev := types.DeviationBps(latest.Price, verified.MedianPrice)
			if dev > fs.config.MaxDeviationBps {
				return types.PriceData{}, ErrCircuitBreaker
			}
		}
	}

	if err := checkTWAPSanity(feedID, verified.MedianPrice); err != nil {
		return types.PriceData{}, err
	}

	fs.lastRoundID++
	pd := types.PriceData{
		FeedID:      feedID,
		Price:       verified.MedianPrice,
		Decimals:    fs.config.Decimals,
		Timestamp:   verified.MedianTimestamp,
		BlockHeight: runtime.ChainHeight(),
		RoundID:     fs.lastRoundID,
		SignerCount: verified.SignerCount,
	}
	fs.history.Push(pd)

	chain.Emit(
		"PriceUpdated",
		"feed_id", feedID,
		"round_id", strconv.FormatUint(pd.RoundID, 10),
		"price", strconv.FormatUint(pd.Price, 10),
		"timestamp", strconv.FormatInt(pd.Timestamp, 10),
		"signers", strconv.Itoa(pd.SignerCount),
	)
	return pd, nil
}

// UpdatePricePacked is the MsgCall-friendly Pull/Push entrypoint; panics on error for atomic rollback.
func UpdatePricePacked(cur realm, feedID, packedObs string) uint64 {
	obs, err := types.ParsePackedObservations(packedObs)
	if err != nil {
		panic(err)
	}
	pd, err := UpdatePrice(cur, feedID, obs)
	if err != nil {
		panic(err)
	}
	return pd.RoundID
}

// UpdatePricesBatchPacked updates multiple feeds atomically in a single transaction.
func UpdatePricesBatchPacked(cur realm, packedBatch string) int {
	updates, err := types.ParsePackedBatch(packedBatch)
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

// --- Read-Only Query API ---

// GetLatestPrice returns the latest recorded PriceData for feedID without enforcing staleness.
func GetLatestPrice(feedID string) (types.PriceData, error) {
	fs, ok := feeds[feedID]
	if !ok {
		return types.PriceData{}, ErrFeedNotFound
	}
	pd, ok := fs.history.Latest()
	if !ok {
		return types.PriceData{}, ErrNoPriceData
	}
	return pd, nil
}

// GetPriceStrict enforces active status and freshness (uses feed HeartbeatSec if maxAgeSec <= 0).
func GetPriceStrict(feedID string, maxAgeSec int64) (types.PriceData, error) {
	if globalPaused {
		return types.PriceData{}, ErrPaused
	}
	fs, ok := feeds[feedID]
	if !ok {
		return types.PriceData{}, ErrFeedNotFound
	}
	if fs.config.Paused {
		return types.PriceData{}, ErrFeedPaused
	}
	pd, ok := fs.history.Latest()
	if !ok {
		return types.PriceData{}, ErrNoPriceData
	}
	limit := maxAgeSec
	if limit <= 0 {
		limit = fs.config.HeartbeatSec
	}
	now := time.Now().Unix()
	if now-pd.Timestamp > limit {
		return types.PriceData{}, ErrStalePrice
	}
	return pd, nil
}

// GetRound retrieves a historical round still retained inside the feed's ring buffer.
func GetRound(feedID string, roundID uint64) (types.PriceData, error) {
	fs, ok := feeds[feedID]
	if !ok {
		return types.PriceData{}, ErrFeedNotFound
	}
	pd, ok := fs.history.GetByRound(roundID)
	if !ok {
		return types.PriceData{}, ErrRoundNotFound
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

// GetFeedConfig returns a copy of the registered FeedConfig.
func GetFeedConfig(feedID string) (types.FeedConfig, error) {
	fs, ok := feeds[feedID]
	if !ok {
		return types.FeedConfig{}, ErrFeedNotFound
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
func ListSigners() []verifier.SignerInfo {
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

// Guardian returns the current emergency Guardian address.
func Guardian() address {
	return guardian
}
