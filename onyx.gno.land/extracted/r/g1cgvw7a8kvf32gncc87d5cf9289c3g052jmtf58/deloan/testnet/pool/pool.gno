// Package pool is a TESTNET-ONLY stand-in for GnoSwap's pool proxy, for
// chains where GnoSwap is not deployed (onyx-1 at launch). It serves the
// exact read API the markets realm uses (ExistsPoolPath, Observe,
// GetSlot0Tick, GetSlot0, GetImplementationPackagePath) with a real
// time-weighted average: every price the owner sets is recorded with its
// block time, and Observe integrates the tick over time exactly as a pool's
// accumulator would. So the TWAP lags a price move the way GnoSwap's does.
//
// Like a new GnoSwap pool, a pool starts with an observation cardinality of 1:
// anyone can raise it with IncreaseObservationCardinalityNext, and the rise
// takes effect at the next price write in a later block, so the launch step
// the mainnet pool needs is rehearsed here too. Ticks are bounded as in
// GnoSwap (MinTick to MaxTick).
//
// Only the owner can set prices, and SetImplementation lets the owner
// rehearse a GnoSwap pool upgrade (the markets stop pricing until their
// oracle is approved again). Never deploy this on mainnet; the release build
// only includes it for testnet builds.
package pool

import (
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	u256 "gno.land/p/onbloc/uint256/v0"
)

// owner is rewritten to the deployer by the testnet build.
const owner = address("g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58")

// implPath is what GetImplementationPackagePath reports; the markets realm
// pins it. Rewritten with the namespace; SetImplementation changes it.
var implPath = "gno.land/r/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/testnet/pool"

// GnoSwap's tick range: a tick beyond it has no price.
const (
	MinTick int32 = -887272
	MaxTick int32 = 887272
)

const maxPoints = 2000 // price history kept per pool (oldest dropped)

type point struct {
	t    int64 // unix seconds the tick took effect
	tick int32
}

type state struct {
	points    []point
	card      uint16 // observation cardinality, as Slot0 reports it
	cardNext  uint16 // what card grows to at the next price write
	locked    bool
	liquidity string // in-range liquidity reported to the markets
}

var pools = avl.NewTree()

func mustOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("testnet pool: only the owner sets prices")
	}
}

func mustTick(tick int32) {
	if tick < MinTick || tick > MaxTick {
		panic("testnet pool: tick out of range")
	}
}

// CreatePool starts a pool at tick, with an observation cardinality of 1.
// Owner only.
func CreatePool(cur realm, poolPath string, tick int32) {
	mustOwner(cur)
	mustTick(tick)
	if pools.Has(poolPath) {
		panic("testnet pool: exists")
	}
	pools.Set(poolPath, &state{points: []point{{time.Now().Unix(), tick}}, card: 1, cardNext: 1,
		liquidity: "1000000000000000000000"})
}

// SetTick moves the price from now on. Owner only. A write in a new block
// also applies a pending cardinality increase, as a swap does on GnoSwap.
func SetTick(cur realm, poolPath string, tick int32) {
	mustOwner(cur)
	mustTick(tick)
	s := mustGet(poolPath)
	now := time.Now().Unix()
	last := &s.points[len(s.points)-1]
	if last.t == now {
		last.tick = tick
		return
	}
	if s.cardNext > s.card {
		s.card = s.cardNext
	}
	s.points = append(s.points, point{now, tick})
	if len(s.points) > maxPoints {
		s.points = s.points[len(s.points)-maxPoints:]
	}
}

// IncreaseObservationCardinalityNext raises the number of observations the
// pool will keep, with GnoSwap's signature. Anyone may call it; it never
// lowers. The new cardinality applies at the next price write.
func IncreaseObservationCardinalityNext(cur realm, token0, token1 string, fee uint32, cardinalityNext uint16) {
	if token1 < token0 {
		token0, token1 = token1, token0
	}
	s := mustGet(token0 + ":" + token1 + ":" + strconv.FormatUint(uint64(fee), 10))
	if cardinalityNext > s.cardNext {
		s.cardNext = cardinalityNext
	}
}

// SetCardinality sets the cardinality at once, lower included, so testers
// can exercise the markets' observation floor. Owner only.
func SetCardinality(cur realm, poolPath string, card uint16) {
	mustOwner(cur)
	s := mustGet(poolPath)
	s.card = card
	if s.cardNext < card {
		s.cardNext = card
	}
}

// SetImplementation changes the path GetImplementationPackagePath reports,
// to rehearse a GnoSwap pool upgrade: every market priced here stops pricing
// until its oracle is approved again. Owner only.
func SetImplementation(cur realm, path string) {
	mustOwner(cur)
	if !strings.HasPrefix(path, "gno.land/r/") {
		panic("testnet pool: not a realm path")
	}
	implPath = path
}

// SetLocked lets testers exercise the markets' locked-pool check. Owner only.
func SetLocked(cur realm, poolPath string, locked bool) {
	mustOwner(cur)
	mustGet(poolPath).locked = locked
}

// SetLiquidity lets testers exercise the markets' liquidity floor. Owner only.
// The stand-in reports it as if it had held for the whole window.
func SetLiquidity(cur realm, poolPath string, liquidity string) {
	mustOwner(cur)
	mustGet(poolPath).liquidity = liquidity
}

func get(poolPath string) *state {
	v := pools.Get(poolPath)
	if v == nil {
		return nil
	}
	return v.(*state)
}

func mustGet(poolPath string) *state {
	s := get(poolPath)
	if s == nil {
		panic("testnet pool: not found")
	}
	return s
}

// ---- GnoSwap-compatible read API ----

func ExistsPoolPath(poolPath string) bool { return get(poolPath) != nil }

func GetImplementationPackagePath() string { return implPath }

// Slot0 mirrors the one method the markets realm reads from GnoSwap's Slot0.
type Slot0 struct{ observationCardinality uint16 }

func (s *Slot0) ObservationCardinality() uint16 { return s.observationCardinality }

func GetSlot0(poolPath string) Slot0 { return Slot0{observationCardinality: mustGet(poolPath).card} }

func GetSlot0Tick(poolPath string) (int32, error) {
	s := get(poolPath)
	if s == nil {
		return 0, errors.New("pool not found")
	}
	return s.points[len(s.points)-1].tick, nil
}

func GetSlot0Unlocked(poolPath string) (bool, error) {
	s := get(poolPath)
	if s == nil {
		return false, errors.New("pool not found")
	}
	return !s.locked, nil
}

// secondsPerLiquidity is the X128 accumulator `ago` seconds back for a
// constant liquidity: base - ago * 2^128 / L. Zero liquidity adds nothing.
func secondsPerLiquidity(liquidity string, ago uint32) string {
	l, err := u256.FromDecimal(liquidity)
	if err != nil {
		return "unreadable"
	}
	base := new(u256.Uint).Lsh(u256.NewUint(1), 200)
	if l.IsZero() {
		return base.Dec()
	}
	per := new(u256.Uint).Div(new(u256.Uint).Lsh(u256.NewUint(1), 128), l)
	back := new(u256.Uint).Mul(per, u256.NewUint(uint64(ago)))
	return new(u256.Uint).Sub(base, back).Dec()
}

// Observe returns tick cumulatives at now - secondsAgo for each entry, like
// GnoSwap's Observe. It errors (as the real pool does with "OLD") when asked
// for a time before the recorded history.
func Observe(poolPath string, secondsAgos []uint32) ([]int64, []string, error) {
	s := get(poolPath)
	if s == nil {
		return nil, nil, errors.New("pool not found")
	}
	now := time.Now().Unix()
	cums := make([]int64, len(secondsAgos))
	spl := make([]string, len(secondsAgos))
	for i, ago := range secondsAgos {
		at := now - int64(ago)
		if at < s.points[0].t {
			return nil, nil, errors.New("OLD")
		}
		cums[i] = cumulative(s.points, at)
		spl[i] = secondsPerLiquidity(s.liquidity, ago)
	}
	return cums, spl, nil
}

// cumulative integrates tick over time from the first point up to `at`.
func cumulative(points []point, at int64) int64 {
	var acc int64
	for i, p := range points {
		if p.t >= at {
			break
		}
		end := at
		if i+1 < len(points) && points[i+1].t < at {
			end = points[i+1].t
		}
		acc += int64(p.tick) * (end - p.t)
	}
	return acc
}
