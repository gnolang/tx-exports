// Package milestone manages Oracle-Gated Team Milestone Locks (#4):
// team tokens lock conditionally in AstroLock with Controller = milestone realm,
// unlock only after 72h+ sustained AstroOracle TWAP + >=90% spot floor,
// and burn permissionlessly upon expiry if KPIs are missed.
package milestone

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/astroiface"
	pmilestone "gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/milestone"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/registry"
)

type scheduleRecord struct {
	LaunchID string
	TokenKey string
	QuoteKey string
	LockID   string
	Schedule *pmilestone.Schedule
}

var (
	inited        bool
	selfAddr      address
	lockAdapter   astroiface.AstroLock
	oracleAdapter astroiface.AstroOracle
	schedules     avl.Tree // launchID -> *scheduleRecord
)

func Init(cur realm) {
	if inited {
		panic("milestone: already initialized")
	}
	if !cur.Previous().IsUserCall() || !registry.IsAdmin(cur.Previous().Address()) {
		panic("milestone: admin EOA only")
	}
	selfAddr = cur.Address()
	schedules = avl.Tree{}
	inited = true
	chain.Emit("MilestoneInit", "admin", cur.Previous().Address().String())
}

func Address() address {
	requireInit()
	return selfAddr
}

func Inited() bool {
	return inited
}

func requireInit() {
	if !inited {
		panic("milestone: call Init first")
	}
}

func requireAdminOrWiring(cur realm) {
	requireInit()
	if cur.Previous().IsUserCall() && registry.IsAdmin(cur.Previous().Address()) {
		return
	}
	wiringPkg := "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/adapters/onyx_wiring"
	if registry.Inited() {
		if p := registry.GetModule("wiring"); p != "" {
			wiringPkg = p
		}
	}
	if !cur.Previous().IsUserCall() && cur.Previous().PkgPath() == wiringPkg {
		return
	}
	panic("milestone: not admin or wiring")
}

func requireAdapters() {
	if lockAdapter == nil || oracleAdapter == nil {
		panic("milestone: AstroLock and AstroOracle adapters not configured")
	}
}

// SetAdapters configures canonical AstroLock and AstroOracle adapters (admin EOA or wiring realm).
func SetAdapters(cur realm, lock astroiface.AstroLock, oracle astroiface.AstroOracle) {
	requireAdminOrWiring(cur)
	if lock == nil || oracle == nil {
		panic("milestone: nil adapter")
	}
	lockAdapter = lock
	oracleAdapter = oracle
	chain.Emit("MilestoneAdaptersSet", "admin", cur.Previous().Address().String())
}

func isAuthorizedCaller(cur realm) bool {
	if cur.Previous().IsUserCall() && registry.IsAdmin(cur.Previous().Address()) {
		return true
	}
	padPkg := "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/pad"
	if registry.Inited() {
		if p := registry.GetModule("pad"); p != "" {
			padPkg = p
		}
	}
	return !cur.Previous().IsUserCall() && cur.Previous().PkgPath() == padPkg
}

// ConfigureSchedule binds an AstroLock LockConditional custody record to KPI milestone verification.
func ConfigureSchedule(
	cur realm,
	launchID, tokenKey, quoteKey, lockID string,
	gradPriceE12, totalSupply, expireHeight int64,
	specs []pmilestone.Spec,
) {
	requireInit()
	requireAdapters()
	if !isAuthorizedCaller(cur) {
		panic("milestone: unauthorized caller")
	}
	if strings.TrimSpace(launchID) == "" || strings.TrimSpace(tokenKey) == "" || strings.TrimSpace(quoteKey) == "" {
		panic("milestone: invalid launch/token/quote keys")
	}
	if schedules.Has(launchID) {
		panic("milestone: schedule already configured")
	}

	info, ok := lockAdapter.GetLock(lockID)
	if !ok {
		panic("milestone: lockID not found in AstroLock")
	}
	if info.Kind != astroiface.LockConditional {
		panic("milestone: lock must be LockConditional")
	}
	if info.Controller != cur.Address() {
		panic("milestone: AstroLock Controller must equal milestone realm")
	}

	var totalSpecAlloc int64
	for _, sp := range specs {
		totalSpecAlloc += sp.Alloc
	}
	if info.Amount < totalSpecAlloc {
		panic("milestone: locked custody amount smaller than milestone allocations")
	}

	sched, err := pmilestone.NewSchedule(gradPriceE12, totalSupply, expireHeight, runtime.ChainHeight(), specs)
	if err != nil {
		panic(err.Error())
	}
	schedules.Set(launchID, &scheduleRecord{
		LaunchID: launchID,
		TokenKey: tokenKey,
		QuoteKey: quoteKey,
		LockID:   lockID,
		Schedule: sched,
	})
	chain.Emit("MilestoneConfigured", "launchID", launchID, "lockID", lockID, "tranches", strconv.Itoa(len(specs)))
}

func getRecord(launchID string) *scheduleRecord {
	v, ok := schedules.Get(launchID)
	if !ok {
		panic("milestone: schedule not found for " + launchID)
	}
	return v.(*scheduleRecord)
}

// StartClock begins the >=72h persistence clock once short-window AstroOracle TWAP qualifies.
func StartClock(cur realm, launchID string, idx int, shortWindowBlocks int64) {
	_ = cur
	requireInit()
	requireAdapters()
	rec := getRecord(launchID)
	shortTWAP, ok := oracleAdapter.GetTWAP(rec.TokenKey, rec.QuoteKey, shortWindowBlocks)
	if !ok {
		panic("milestone: oracle short TWAP unavailable")
	}
	if err := rec.Schedule.StartClock(idx, runtime.ChainHeight(), shortTWAP); err != nil {
		panic(err.Error())
	}
	chain.Emit("MilestoneClockStarted", "launchID", launchID, "idx", strconv.Itoa(idx), "height", strconv.FormatInt(runtime.ChainHeight(), 10))
}

// ConfirmUnlock verifies long-window TWAP & 90% spot floor; resets clock on dip or releases AstroLock on pass.
func ConfirmUnlock(cur realm, launchID string, idx int, longWindowBlocks int64) (released int64, reset bool) {
	_ = cur
	requireInit()
	requireAdapters()
	rec := getRecord(launchID)
	longTWAP, ok := oracleAdapter.GetTWAP(rec.TokenKey, rec.QuoteKey, longWindowBlocks)
	if !ok {
		panic("milestone: oracle long TWAP unavailable")
	}
	amt, didReset, err := rec.Schedule.ConfirmUnlock(idx, runtime.ChainHeight(), longTWAP)
	if err != nil {
		panic(err.Error())
	}
	if didReset {
		chain.Emit("MilestoneClockReset", "launchID", launchID, "idx", strconv.Itoa(idx))
		return 0, true
	}
	if err := lockAdapter.ReleaseConditional(rec.LockID, amt, cur); err != nil {
		panic("milestone: ReleaseConditional failed: " + err.Error())
	}
	chain.Emit("MilestoneUnlocked", "launchID", launchID, "idx", strconv.Itoa(idx), "amount", strconv.FormatInt(amt, 10))
	return amt, false
}

// BurnExpired permanently burns an unmet team allocation after ExpireHeight. Permissionless & NEVER paused.
func BurnExpired(cur realm, launchID string, idx int) int64 {
	requireInit()
	requireAdapters()
	rec := getRecord(launchID)
	amt, err := rec.Schedule.BurnExpired(idx, runtime.ChainHeight())
	if err != nil {
		panic(err.Error())
	}
	if err := lockAdapter.BurnConditional(rec.LockID, amt, cur); err != nil {
		panic("milestone: BurnConditional failed: " + err.Error())
	}
	chain.Emit("MilestoneBurned", "launchID", launchID, "idx", strconv.Itoa(idx), "amount", strconv.FormatInt(amt, 10))
	return amt
}

// UnlockedCount reports how many milestones a launch has unlocked.
func UnlockedCount(launchID string) int {
	if !inited {
		return 0
	}
	v, ok := schedules.Get(launchID)
	if !ok {
		return 0
	}
	rec := v.(*scheduleRecord)
	cnt := 0
	for _, it := range rec.Schedule.Items {
		if it.Unlocked {
			cnt++
		}
	}
	return cnt
}

// HasUnlockedMilestone reports whether >=1 milestone has unlocked (required for 10% Perp fee share).
func HasUnlockedMilestone(launchID string) bool {
	return UnlockedCount(launchID) > 0
}

func Render(path string) string {
	_ = path
	if !inited {
		return "# Astro Fun Milestones\n\n> Not initialized.\n"
	}
	out := "# Astro Fun Oracle-Gated Milestones\n\n- Configured Launches: `" + strconv.Itoa(schedules.Size()) + "`\n\n"
	schedules.Iterate("", "", func(key string, value any) bool {
		rec := value.(*scheduleRecord)
		out += "- **" + key + "** (unlocked `" + strconv.Itoa(UnlockedCount(key)) + "/" + strconv.Itoa(len(rec.Schedule.Items)) + "`)\n"
		return false
	})
	return out
}

func resetForTest() {
	inited = false
	selfAddr = ""
	lockAdapter = nil
	oracleAdapter = nil
	schedules = avl.Tree{}
}
