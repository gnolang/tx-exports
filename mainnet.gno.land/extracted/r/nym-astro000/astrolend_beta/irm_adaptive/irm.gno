// Package irm_adaptive implements a stateful Adaptive Curve IRM module for AstroLend
// using deterministic 128-bit integer trapezoidal integration (p/astrolend/math).
// Hot-swappable at Level 2 without migrating funds in core_v1.
package irm_adaptive

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-astro000/astrolend_beta/fp"
	"gno.land/p/nym-astro000/astrolend_beta/interfaces"
	"gno.land/p/nym-astro000/astrolend_beta/math"
	"gno.land/p/nym-astro000/astrolend_beta/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/nym-astro000/astrolend_beta/core_v1"
)

const DefaultFallbackAdminPath = "gno.land/r/nym-astro000/astrolend_beta/governance"

type adaptiveIRM struct{}

var (
	selfAddr             address
	admin                address
	pendingAdmin         address
	coreAddr             address
	timelockSec          int64 = types.DefaultTimelockSec
	pendingCoreAddr      address
	pendingCoreValidAt   int64
	pendingCoreSet       bool
	params               math.AdaptiveIRMParams
	pendingParams        math.AdaptiveIRMParams
	pendingParamsValidAt int64
	pendingParamsSet     bool
	rateAtTarget         avl.Tree // string(MarketID) -> uint64 (per-sec WAD)
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = chain.PackageAddress(DefaultFallbackAdminPath)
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

func Address() address      { return selfAddr }
func Admin() address        { return admin }
func PendingAdmin() address { return pendingAdmin }

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() || candidate == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = candidate
	chain.Emit("IRMAdminProposed", "admin", admin.String(), "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
	if !pendingAdmin.IsValid() || cur.Previous().Address() != pendingAdmin {
		panic(types.ErrUnauthorized)
	}
	old := admin
	admin = pendingAdmin
	pendingAdmin = address("")
	chain.Emit("IRMAdminAccepted", "old", old.String(), "new", admin.String())
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = address("")
}

func validateParams(p math.AdaptiveIRMParams) {
	maxAllowedRate := (5 * fp.WAD) / fp.SecPerYear                 // 500% APR hard cap
	minAllowedRate := uint64(1_000_000_000_000_000) / fp.SecPerYear // 0.1% APR floor
	maxAdjustSpeed := uint64(200) * (fp.WAD / fp.SecPerYear)
	if p.TargetUtilWad == 0 || p.TargetUtilWad >= fp.WAD ||
		p.CurveSteepness < fp.WAD || p.CurveSteepness > 10*fp.WAD ||
		p.AdjustSpeedWad == 0 || p.AdjustSpeedWad > maxAdjustSpeed ||
		p.MinRateAtTarget < minAllowedRate || p.MinRateAtTarget > p.MaxRateAtTarget ||
		p.MaxRateAtTarget > maxAllowedRate || p.InitRateAtTarget < p.MinRateAtTarget || p.InitRateAtTarget > p.MaxRateAtTarget {
		panic(types.ErrInvalidConfig)
	}
}

func SetCoreAddress(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic(types.ErrInvalidConfig)
	}
	if rateAtTarget.Size() > 0 {
		panic(types.ErrTimelockNotElapsed)
	}
	coreAddr = addr
	chain.Emit("IRMCoreAddressSet", "core_addr", addr.String())
}

func ProposeCoreAddress(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic(types.ErrInvalidConfig)
	}
	pendingCoreAddr = addr
	pendingCoreValidAt = time.Now().Unix() + timelockSec
	pendingCoreSet = true
	chain.Emit("IRMCoreAddressProposed", "core_addr", addr.String(), "valid_at", strconv.FormatInt(pendingCoreValidAt, 10))
}

func AcceptCoreAddress(cur realm) {
	assertAdmin(cur)
	if !pendingCoreSet {
		panic(types.ErrNoPendingChange)
	}
	if time.Now().Unix() < pendingCoreValidAt {
		panic(types.ErrTimelockNotElapsed)
	}
	coreAddr = pendingCoreAddr
	pendingCoreAddr = address("")
	pendingCoreValidAt = 0
	pendingCoreSet = false
	chain.Emit("IRMCoreAddressSet", "core_addr", coreAddr.String())
}

func CancelPendingCoreAddress(cur realm) {
	assertAdmin(cur)
	pendingCoreAddr = address("")
	pendingCoreValidAt = 0
	pendingCoreSet = false
}

func SetParams(cur realm, p math.AdaptiveIRMParams) {
	assertAdmin(cur)
	validateParams(p)
	if rateAtTarget.Size() > 0 {
		panic(types.ErrTimelockNotElapsed)
	}
	params = p
	chain.Emit("IRMParamsUpdated", "target_util", strconv.FormatUint(p.TargetUtilWad, 10), "max_rate", strconv.FormatUint(p.MaxRateAtTarget, 10))
}

func ProposeParams(cur realm, p math.AdaptiveIRMParams) {
	assertAdmin(cur)
	validateParams(p)
	pendingParams = p
	pendingParamsValidAt = time.Now().Unix() + timelockSec
	pendingParamsSet = true
	chain.Emit("IRMParamsProposed", "target_util", strconv.FormatUint(p.TargetUtilWad, 10), "valid_at", strconv.FormatInt(pendingParamsValidAt, 10))
}

func AcceptParams(cur realm) {
	assertAdmin(cur)
	if !pendingParamsSet {
		panic(types.ErrNoPendingChange)
	}
	if time.Now().Unix() < pendingParamsValidAt {
		panic(types.ErrTimelockNotElapsed)
	}
	params = pendingParams
	pendingParams = math.AdaptiveIRMParams{}
	pendingParamsValidAt = 0
	pendingParamsSet = false
	chain.Emit("IRMParamsUpdated", "target_util", strconv.FormatUint(params.TargetUtilWad, 10), "max_rate", strconv.FormatUint(params.MaxRateAtTarget, 10))
}

func CancelPendingParams(cur realm) {
	assertAdmin(cur)
	pendingParams = math.AdaptiveIRMParams{}
	pendingParamsValidAt = 0
	pendingParamsSet = false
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
