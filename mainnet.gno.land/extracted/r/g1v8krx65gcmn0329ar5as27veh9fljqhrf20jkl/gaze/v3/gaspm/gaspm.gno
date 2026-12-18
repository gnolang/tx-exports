// Package gaspm is the metric market factory of Gaze.
//
// It ports GasPM.sol, which builds markets on the EVM base fee. A Gno realm has
// no base fee accessor, so the equivalent series is a reporter fed metric with
// the same statistics the Solidity contract offers: current value, average,
// maximum, minimum, spread, and windowed averages since a market was created.
// The factory keeps the ownership, reward, cooldown, and public creation rules
// of the original.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// The economic design is theirs; the Gno adaptation is described in
// docs/PORTING.md. See README.md for the credit.
package gaspm

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
)

// Denom is the collateral denom of metric markets.
const Denom = "ugnot"

// WindowSize caps the rolling views. Since-open intervals use the full history.
const WindowSize = 32

// Kind is the market condition of a metric market.
type Kind int

const (
	// GTE wins when the value is at or above the threshold.
	GTE Kind = iota
	// LTE wins when the value is at or below the threshold.
	LTE
	// RangeMarket wins when the value stays inside the interval.
	RangeMarket
	// SpreadMarket wins when the max minus min of the window is at least the
	// threshold.
	SpreadMarket
	// AverageMarket wins when the window average is at or above the threshold.
	AverageMarket
)

// Observation is one metric sample.
type Observation struct {
	Value     *uint256.Uint
	Timestamp int64
	Height    int64
}

// Market is the factory record of a metric market.
type Market struct {
	MarketId   string
	Kind       Kind
	Threshold  *uint256.Uint
	Upper      *uint256.Uint
	Window     int
	CreatedAt  int64
	StartIndex int // first observation recorded after creation
	EndIndex   int // exclusive, frozen at settlement
	Deadline   int64
	// Windowed markets count only the samples recorded after creation.
	Windowed bool
	// StartValue is the metric value when the market opened, and StartHeight
	// is the chain height at that moment.
	StartValue  *uint256.Uint
	StartHeight int64
	Resolved    bool
	Outcome     bool
}

var (
	markets     *avl.Tree
	marketIndex *avl.Tree
	marketCount int

	owner              address
	rewardAmount       *uint256.Uint
	rewardCooldown     int64
	lastRewardAt       int64
	publicCreation     bool
	reporters          *avl.Tree
	maxRewardSamples   int64
	observationReward  *uint256.Uint
)

func init() {
	markets = avl.NewTree()
	marketIndex = avl.NewTree()
	reporters = avl.NewTree()
	rewardAmount = uint256.Zero()
	observationReward = uint256.Zero()
	rewardCooldown = 3600
	publicCreation = true
	// Deployment and init are one transaction, so the origin caller is the
	// account that deployed the factory.
	owner = unsafe.OriginCaller()
	chain.Emit("OwnershipTransferred", "owner", owner.String())
}

func thisAddr() address {
	return unsafe.CurrentRealm().Address()
}

func callerAddr() address {
	return unsafe.PreviousRealm().Address()
}

func nowUnix() int64 {
	return time.Now().Unix()
}

func zero() *uint256.Uint {
	return uint256.Zero()
}

func indexKey(i int) string {
	out := strconv.Itoa(i)
	for len(out) < 10 {
		out = "0" + out
	}
	return out
}

// Owner returns the factory owner.
func Owner() address {
	return owner
}

func requireOwner() {
	if callerAddr() != owner {
		errors.Fail(errors.Unauthorized, "caller is not the owner")
	}
}

// AddReporter authorizes a metric reporter. Only the owner adds reporters, and a
// reporter must be a canonical address.
func AddReporter(cur realm, reporter address) {
	requireOwner()
	errors.RequireAddress("reporter", reporter)
	reporters.Set(reporter.String(), true)
}

// RemoveReporter revokes a metric reporter. Only the owner removes reporters.
func RemoveReporter(cur realm, reporter address) {
	requireOwner()
	if !reporters.Has(reporter.String()) {
		errors.Fail(errors.NotFound, "reporter is not registered")
	}
	reporters.Remove(reporter.String())
}

// IsReporter reports whether an address may submit observations.
func IsReporter(reporter address) bool {
	return reporters.Has(reporter.String())
}

// Update records a metric observation. Only one observation per block is taken.
func Update(cur realm, value string) {
	if !IsReporter(callerAddr()) {
		errors.Fail(errors.Unauthorized, "caller is not a reporter")
	}
	height := runtime.ChainHeight()
	if sampleCount > 0 && blockAt(sampleCount-1, 1).Last.Height == height {
		errors.Fail(errors.State, "already updated in this block")
	}
	sample := math.ParseDecimal(value)
	recordObservation(Observation{Value: sample, Timestamp: nowUnix(), Height: height})
	payObservationReward(cur, callerAddr())
	chain.Emit("Updated", "value", sample.String())
}

// Current returns the most recent value.
func Current() *uint256.Uint {
	return latest(sampleCount)
}

// Observations returns the newest samples in the rolling window.
func Observations(count int) []Observation {
	out := []Observation{}
	if count > ObservationCount() {
		count = ObservationCount()
	}
	for i := 0; i < count; i++ {
		o := blockAt(sampleCount-1-i, 1).Last
		o.Value = o.Value.Clone()
		out = append(out, o)
	}
	return out
}

// ObservationCount returns the number of samples in the rolling window.
func ObservationCount() int {
	if sampleCount > WindowSize {
		return WindowSize
	}
	return sampleCount
}

// Average returns the average of the newest n samples.
func Average(n int) *uint256.Uint {
	_, avg, _, _ := rollingStats(n, sampleCount)
	return avg
}

// Max returns the maximum of the newest n samples.
func Max(n int) *uint256.Uint {
	_, _, max, _ := rollingStats(n, sampleCount)
	return max
}

// Min returns the minimum of the newest n samples.
func Min(n int) *uint256.Uint {
	_, _, _, min := rollingStats(n, sampleCount)
	return min
}

// Spread returns max minus min over the newest n samples.
func Spread(n int) *uint256.Uint {
	_, _, max, min := rollingStats(n, sampleCount)
	return math.Sub(max, min)
}

// SetReward configures the creation reward and its cooldown.
func SetReward(cur realm, amount, cooldown int64) {
	requireOwner()
	if cooldown <= 0 {
		errors.Fail(errors.Validation, "invalid cooldown")
	}
	rewardAmount = math.Amount("amount", amount)
	rewardCooldown = cooldown
	chain.Emit("RewardConfigured", "amount", rewardAmount.String(), "cooldown", math.FormatI64(cooldown))
}

// SetPublicCreation toggles whether anyone may create markets.
func SetPublicCreation(cur realm, enabled bool) {
	requireOwner()
	publicCreation = enabled
	chain.Emit("PublicCreationSet", "enabled", boolString(enabled))
}

// TransferOwnership hands the factory to a new owner, which must be a canonical
// address.
func TransferOwnership(cur realm, next address) {
	requireOwner()
	errors.RequireAddress("owner", next)
	owner = next
	chain.Emit("OwnershipTransferred", "owner", next.String())
}

// Withdraw sends factory collateral to the owner.
func Withdraw(cur realm, to address, amount int64) {
	requireOwner()
	errors.RequireAddress("to", to)
	if amount <= 0 {
		errors.Fail(errors.Validation, "withdrawal must be positive")
	}
	have := banker.NewReadonlyBanker().GetCoin(thisAddr(), Denom)
	if have < amount {
		errors.Fail(errors.Transfer, "balance below withdrawal")
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(thisAddr(), to,
		chain.NewCoins(chain.NewCoin(Denom, amount)))
}

// CreateMarket opens a metric market with the supplied condition.
func CreateMarket(
	cur realm, description string, kind Kind, threshold, upper string, window int, close int64,
) (string, string) {
	return createMetric(cur, description, kind, math.ParseDecimal(threshold),
		math.ParseDecimal(upper), window, close, false)
}

// payReward sends the configured creation reward to the creator when the
// cooldown has elapsed.
func payReward(cur realm) {
	if rewardAmount.IsZero() || lastRewardAt+rewardCooldown > nowUnix() {
		return
	}
	have := banker.NewReadonlyBanker().GetCoin(thisAddr(), Denom)
	if uint256.NewUint(uint64(have)).Lt(rewardAmount) {
		return
	}
	lastRewardAt = nowUnix()
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(thisAddr(), callerAddr(),
		chain.NewCoins(chain.NewCoin(Denom, math.ToInt64(rewardAmount))))
	chain.Emit("RewardPaid", "to", callerAddr().String(), "amount", rewardAmount.String())
}

// BatchCreate opens several markets in one call. The caller creates them, as
// with CreateMarket: the creation rule applies to the caller, and the caller
// receives a creation reward at most once per cooldown.
func BatchCreate(cur realm, requests []Kind, descriptions []string, thresholds, uppers []*uint256.Uint,
	windows []int, closes []int64) []string {
	if len(requests) != len(descriptions) || len(thresholds) != len(descriptions) ||
		len(uppers) != len(descriptions) || len(windows) != len(descriptions) ||
		len(closes) != len(descriptions) {
		errors.Fail(errors.Validation, "batch length mismatch")
	}
	out := []string{}
	for i := 0; i < len(descriptions); i++ {
		id, _ := createMetric(cur, descriptions[i], requests[i], thresholds[i], uppers[i], windows[i], closes[i], false)
		out = append(out, id)
	}
	return out
}

// Resolve settles a metric market against the recorded series.
func Resolve(cur realm, marketId string) bool {
	m := getMarket(marketId)
	if m.Resolved {
		errors.Fail(errors.State, "already resolved")
	}
	info := pamm.MarketInfo(marketId)
	outcome := evaluate(m)
	end := endIndex(m)
	if nowUnix() < info.Close {
		if !info.CanClose || !outcome {
			errors.Fail(errors.Timing, "metric condition is not ready to settle")
		}
		pamm.CloseMarket(cross(cur), marketId)
	}
	pamm.Resolve(cross(cur), marketId, outcome)
	m.EndIndex = end
	m.Resolved = true
	m.Outcome = outcome
	chain.Emit("MarketResolved", "marketId", marketId, "outcome", boolString(outcome))
	return outcome
}

func evaluate(m *Market) bool {
	count, windowAvg, windowMax, windowMin := windowMetrics(m)
	if count == 0 {
		return false
	}
	spread := math.Sub(windowMax, windowMin)
	switch m.Kind {
	case GTE:
		return windowMax.Gte(m.Threshold)
	case LTE:
		return windowMin.Lte(m.Threshold)
	case RangeMarket:
		return windowMax.Lte(m.Upper) && windowMin.Gte(m.Threshold)
	case SpreadMarket:
		return spread.Gte(m.Threshold)
	case AverageMarket:
		return windowAvg.Gte(m.Threshold)
	case Peak:
		return windowMax.Gte(m.Threshold)
	case Trough:
		return windowMin.Lte(m.Threshold)
	case VolatilityMarket:
		return spread.Gte(m.Threshold)
	case StabilityMarket:
		return count > 0 && spread.Lte(m.Threshold)
	case SpotMarket:
		return latest(endIndex(m)).Gte(m.Threshold)
	case BreakoutMarket:
		return latest(endIndex(m)).Gt(m.Upper)
	case ComparisonMarket:
		current := latest(endIndex(m))
		return current.Gte(m.StartValue) && math.Sub(current, m.StartValue).Gte(m.Threshold)
	}
	return false
}

func getMarket(marketId string) *Market {
	v := markets.Get(marketId)
	if v == nil {
		errors.Fail(errors.NotFound, "unknown market")
	}
	return v.(*Market)
}

// Info returns a copy of the factory record of a market. The copy shares no
// pointer with the stored record, so a caller in another realm cannot write the
// condition through it.
func Info(marketId string) Market {
	m := *getMarket(marketId)
	m.Threshold = m.Threshold.Clone()
	m.Upper = m.Upper.Clone()
	m.StartValue = m.StartValue.Clone()
	return m
}

// MarketCount returns the number of markets.
func MarketCount() int {
	return marketCount
}

// MarketAt returns the market id at an index.
func MarketAt(i int) (string, bool) {
	v := marketIndex.Get(indexKey(i))
	if v == nil {
		return "", false
	}
	return v.(string), true
}

// RewardConfig returns the reward amount and cooldown.
func RewardConfig() (*uint256.Uint, int64) {
	return rewardAmount.Clone(), rewardCooldown
}

// PublicCreation reports whether anyone may create a market.
func PublicCreation() bool {
	return publicCreation
}

func boolString(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

// Render shows the metric series and the factory state.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Gaze metric markets\n\n")
	b.WriteString("observations: " + strconv.Itoa(ObservationCount()) + "\n")
	b.WriteString("current: " + Current().String() + "\n")
	b.WriteString("average: " + Average(ObservationCount()).String() + "\n")
	b.WriteString("max: " + Max(ObservationCount()).String() + "\n")
	b.WriteString("min: " + Min(ObservationCount()).String() + "\n")
	b.WriteString("spread: " + Spread(ObservationCount()).String() + "\n")
	b.WriteString("public creation: " + boolString(publicCreation) + "\n")
	b.WriteString("markets: " + strconv.Itoa(marketCount) + "\n")
	if path != "" {
		m := getMarket(path)
		b.WriteString("\nmarket " + path + "\n")
		b.WriteString("- kind: " + strconv.Itoa(int(m.Kind)) + "\n")
		b.WriteString("- threshold: " + m.Threshold.String() + "\n")
		b.WriteString("- window: " + strconv.Itoa(m.Window) + "\n")
		b.WriteString("- resolved: " + boolString(m.Resolved) + "\n")
	}
	return b.String()
}
