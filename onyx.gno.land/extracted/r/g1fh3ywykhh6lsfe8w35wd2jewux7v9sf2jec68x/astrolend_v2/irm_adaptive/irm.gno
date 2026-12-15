// Package irm_adaptive implements a stateful Adaptive Curve IRM module for AstroLend
// using deterministic 128-bit integer trapezoidal integration (p/astrolend/math).
// Hot-swappable at Level 2 without migrating funds in core_v1.
package irm_adaptive

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/interfaces"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/core_v1"
)

const DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")

type adaptiveIRM struct{}

var (
	selfAddr     address
	admin        address
	coreAddr     address
	params       math.AdaptiveIRMParams
	rateAtTarget avl.Tree // string(MarketID) -> uint64 (per-sec WAD)
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	coreAddr = core_v1.Address()
	params = math.DefaultAdaptiveIRMParams()
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func Address() address { return selfAddr }
func Admin() address   { return admin }

func SetCoreAddress(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic(types.ErrInvalidConfig)
	}
	coreAddr = addr
}

func SetParams(cur realm, p math.AdaptiveIRMParams) {
	assertAdmin(cur)
	if p.TargetUtilWad == 0 || p.TargetUtilWad >= fp.WAD || p.CurveSteepness < fp.WAD || p.MinRateAtTarget > p.MaxRateAtTarget {
		panic(types.ErrInvalidConfig)
	}
	params = p
}

// RegisterInCore binds this IRM instance into core_v1 (core_v1 admin must AuthorizeModule first).
func RegisterInCore(cur realm, irmID string) {
	assertAdmin(cur)
	core_v1.RegisterIRM(cross(cur), irmID, &adaptiveIRM{})
}

// IRMHandle exposes interfaces.IRM for tests or alternative core instances.
func IRMHandle() interfaces.IRM { return &adaptiveIRM{} }

func RateAtTarget(marketID string) uint64 {
	v := rateAtTarget.Get(marketID)
	if v == nil {
		return params.InitRateAtTarget
	}
	return v.(uint64)
}

func (a *adaptiveIRM) BorrowRate(cur realm, m types.MarketParams, s types.MarketState) uint64 {
	caller := cur.Previous().Address()
	if coreAddr.IsValid() && caller != coreAddr && caller != admin {
		panic(types.ErrUnauthorized)
	}
	now := time.Now().Unix()
	var dt uint64
	if now > s.LastUpdate {
		dt = uint64(now - s.LastUpdate)
	}
	id := string(m.ID)
	startRate := RateAtTarget(id)
	avgBorrow, endTarget := math.ComputeAdaptiveRate(params, startRate, s.TotalSupplyAssets, s.TotalBorrowAssets, dt)
	rateAtTarget.Set(id, endTarget)
	chain.Emit("RateAtTargetUpdated", "market_id", id, "rate_at_target", strconv.FormatUint(endTarget, 10), "avg_borrow", strconv.FormatUint(avgBorrow, 10))
	return avgBorrow
}

func (a *adaptiveIRM) BorrowRateView(m types.MarketParams, s types.MarketState, nowUnix int64) uint64 {
	var dt uint64
	if nowUnix > s.LastUpdate {
		dt = uint64(nowUnix - s.LastUpdate)
	}
	startRate := RateAtTarget(string(m.ID))
	avgBorrow, _ := math.ComputeAdaptiveRate(params, startRate, s.TotalSupplyAssets, s.TotalBorrowAssets, dt)
	return avgBorrow
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# AstroLend Adaptive Curve IRM\n\n")
	b.WriteString("| MarketID | RateAtTarget (WAD/sec) |\n|---|---:|\n")
	rateAtTarget.Iterate("", "", func(k string, v any) bool {
		b.WriteString("| `" + k + "` | " + strconv.FormatUint(v.(uint64), 10) + " |\n")
		return false
	})
	return b.String()
}
