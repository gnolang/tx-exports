// Package perp_gate implements Astro Perpetual 3x Micro-Perp eligibility gating (#6),
// Isolated Perp Insurance Buffers (seeded by 30% Graduation Fee + 40% Perp Fee),
// automatic Reduce-Only circuit breakers, and Isolated Astro Lending market proposals.
package perp_gate

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/ammmath"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/astroiface"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/perprisk"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/registry"
)

type MarketRecord struct {
	LaunchID          string
	TokenKey          string
	QuoteKey          string
	PerpID            string
	LendingID         string
	CirculatingTokens int64
	LPLocked          bool
	CurrentOICap      int64
	InsuranceBuffer   int64
	ReduceOnly        bool
	CircuitReason     string
}

var (
	inited         bool
	oracleAdapter  astroiface.AstroOracle
	lockAdapter    astroiface.AstroLock
	perpAdapter    astroiface.AstroPerpetual
	lendingAdapter astroiface.AstroLending
	marginAssetKey string
	gateParams     perprisk.GateParams
	markets        avl.Tree // launchID -> *MarketRecord
)

func Init(cur realm) {
	if inited {
		panic("perp_gate: already initialized")
	}
	if !cur.Previous().IsUserCall() || !registry.IsAdmin(cur.Previous().Address()) {
		panic("perp_gate: admin EOA only")
	}
	gateParams = perprisk.DefaultGateParams()
	markets = avl.Tree{}
	inited = true
	chain.Emit("PerpGateInit", "admin", cur.Previous().Address().String())
}

func requireInit() {
	if !inited {
		panic("perp_gate: call Init first")
	}
}

func requireAdmin(cur realm) {
	requireInit()
	if !cur.Previous().IsUserCall() || !registry.IsAdmin(cur.Previous().Address()) {
		panic("perp_gate: not admin")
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
	panic("perp_gate: not admin or wiring")
}

func expectedPadPkg() string {
	if registry.Inited() {
		if p := registry.GetModule("pad"); p != "" {
			return p
		}
	}
	return "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/pad"
}

func requirePadOrAdmin(cur realm) {
	requireInit()
	if cur.Previous().IsUserCall() && registry.IsAdmin(cur.Previous().Address()) {
		return
	}
	if !cur.Previous().IsUserCall() && cur.Previous().PkgPath() == expectedPadPkg() {
		return
	}
	panic("perp_gate: unauthorized caller")
}

// SetAdapters registers canonical Astro protocol adapters and Astro Stable margin key.
func SetAdapters(
	cur realm,
	oracle astroiface.AstroOracle,
	lock astroiface.AstroLock,
	perp astroiface.AstroPerpetual,
	lending astroiface.AstroLending,
	marginKey string,
) {
	requireAdminOrWiring(cur)
	if oracle == nil || lock == nil || perp == nil {
		panic("perp_gate: oracle, lock, and perp adapters required")
	}
	marginKey = strings.TrimSpace(marginKey)
	if marginKey == "" {
		panic("perp_gate: marginAssetKey required")
	}
	oracleAdapter = oracle
	lockAdapter = lock
	perpAdapter = perp
	lendingAdapter = lending
	marginAssetKey = marginKey
	chain.Emit("PerpGateAdaptersSet", "marginKey", marginKey)
}

func getRecord(launchID string) *MarketRecord {
	v, ok := markets.Get(launchID)
	if !ok {
		panic("perp_gate: unregistered launch " + launchID)
	}
	return v.(*MarketRecord)
}

// RegisterGraduatedToken seeds a token's isolated Perp Insurance Buffer upon DEX graduation.
func RegisterGraduatedToken(
	cur realm,
	launchID, tokenKey, quoteKey string,
	circulatingTokens int64,
	lpLocked bool,
	initialInsuranceSeed int64,
) {
	requirePadOrAdmin(cur)
	if launchID == "" || tokenKey == "" || quoteKey == "" || circulatingTokens <= 0 || initialInsuranceSeed < 0 {
		panic("perp_gate: invalid graduated token parameters")
	}
	if markets.Has(launchID) {
		panic("perp_gate: token already registered")
	}
	markets.Set(launchID, &MarketRecord{
		LaunchID:          launchID,
		TokenKey:          tokenKey,
		QuoteKey:          quoteKey,
		CirculatingTokens: circulatingTokens,
		LPLocked:          lpLocked,
		InsuranceBuffer:   initialInsuranceSeed,
	})
	chain.Emit("GraduatedTokenRegistered", "launchID", launchID, "insuranceSeed", strconv.FormatInt(initialInsuranceSeed, 10))
}

func buildSnapshot(rec *MarketRecord, twapWindowBlocks int64) perprisk.Snapshot {
	if oracleAdapter == nil || lockAdapter == nil {
		panic("perp_gate: adapters not configured")
	}
	twap, ok := oracleAdapter.GetTWAP(rec.TokenKey, rec.QuoteKey, twapWindowBlocks)
	if !ok {
		return perprisk.Snapshot{
			ListedDEX:         true,
			NowHeight:         runtime.ChainHeight(),
			CirculatingTokens: rec.CirculatingTokens,
			LockedTokens:      lockAdapter.TotalLockedByToken(rec.TokenKey),
			LPLocked:          rec.LPLocked,
		}
	}
	return perprisk.Snapshot{
		ListedDEX:         true,
		NowHeight:         runtime.ChainHeight(),
		CirculatingTokens: rec.CirculatingTokens,
		LockedTokens:      lockAdapter.TotalLockedByToken(rec.TokenKey),
		LPLocked:          rec.LPLocked,
		Oracle:            twap,
	}
}

// ActivateMicroPerp opens a 3x aUSD-margined isolated Micro-Perp once all 5 hard risk checks pass.
func ActivateMicroPerp(cur realm, launchID string, twapWindowBlocks int64) string {
	requireInit()
	if registry.IsPaused("perp_open") {
		panic("perp_gate: perp activation paused")
	}
	if perpAdapter == nil {
		panic("perp_gate: perp adapter not configured")
	}
	rec := getRecord(launchID)
	if rec.PerpID != "" {
		panic("perp_gate: micro-perp already active")
	}
	snap := buildSnapshot(rec, twapWindowBlocks)
	cfg, err := perprisk.BuildMicroPerpConfig(rec.TokenKey, rec.QuoteKey, marginAssetKey, snap, gateParams)
	if err != nil {
		panic(err.Error())
	}
	perpID, err := perpAdapter.CreateMicroMarket(cfg, cur)
	if err != nil {
		panic("perp_gate: CreateMicroMarket failed: " + err.Error())
	}
	rec.PerpID = perpID
	rec.CurrentOICap = cfg.MaxOIQuote
	rec.ReduceOnly = false
	rec.CircuitReason = ""
	chain.Emit("MicroPerpActivated", "launchID", launchID, "perpID", perpID, "oiCap", strconv.FormatInt(cfg.MaxOIQuote, 10))
	return perpID
}

// SyncPerpRisk enforces stale-oracle / depth-floor Reduce-Only protection & hysteresis OI cap updates. NEVER paused.
func SyncPerpRisk(cur realm, launchID string, twapWindowBlocks int64) perprisk.RiskAction {
	requireInit()
	if perpAdapter == nil {
		panic("perp_gate: perp adapter not configured")
	}
	rec := getRecord(launchID)
	if rec.PerpID == "" {
		panic("perp_gate: micro-perp not active")
	}
	snap := buildSnapshot(rec, twapWindowBlocks)
	act := perprisk.EvaluateCircuitBreaker(snap, rec.CurrentOICap, gateParams)
	if act.ShouldReduceOnly {
		if !rec.ReduceOnly || rec.CircuitReason != act.Reason {
			if err := perpAdapter.SetReduceOnly(rec.PerpID, true, act.Reason, cur); err != nil {
				panic("perp_gate: SetReduceOnly failed: " + err.Error())
			}
			rec.ReduceOnly = true
			rec.CircuitReason = act.Reason
			chain.Emit("PerpCircuitBreaker", "launchID", launchID, "reduceOnly", "true", "reason", act.Reason)
		}
		return act
	}
	if rec.ReduceOnly {
		if err := perpAdapter.SetReduceOnly(rec.PerpID, false, "healthy", cur); err != nil {
			panic("perp_gate: clear ReduceOnly failed: " + err.Error())
		}
		rec.ReduceOnly = false
		rec.CircuitReason = ""
		chain.Emit("PerpCircuitBreaker", "launchID", launchID, "reduceOnly", "false", "reason", "healthy")
	}
	if act.ShouldUpdateCap && act.NextOICap > 0 {
		if err := perpAdapter.UpdateOpenInterestCap(rec.PerpID, act.NextOICap, cur); err != nil {
			panic("perp_gate: UpdateOpenInterestCap failed: " + err.Error())
		}
		rec.CurrentOICap = act.NextOICap
		chain.Emit("PerpOICapSynced", "launchID", launchID, "oiCap", strconv.FormatInt(act.NextOICap, 10))
	}
	return act
}

// RoutePerpFee implements exact Tier 4A conservation (40% Insurance up to 15% OI_max, 30% Treasury, 20% Believer, 10% Creator if >=1 Milestone).
func RoutePerpFee(cur realm, launchID string, totalFee int64, creatorHasMilestone bool) (toInsurance, toTreasury, toBeliever, toCreator int64) {
	requirePadOrAdmin(cur)
	if totalFee <= 0 {
		panic("perp_gate: totalFee must be positive")
	}
	rec := getRecord(launchID)

	rawIns := ammmath.MulDiv(totalFee, 4000, astroiface.BPS)
	rawTre := ammmath.MulDiv(totalFee, 3000, astroiface.BPS)
	rawBel := ammmath.MulDiv(totalFee, 2000, astroiface.BPS)
	rawCre := totalFee - rawIns - rawTre - rawBel

	// Cap Isolated Insurance at 15% of Max OI; overflow splits 50/50 between Treasury and Believer Yield.
	insTarget := ammmath.MulDiv(rec.CurrentOICap, 1500, astroiface.BPS)
	if insTarget <= 0 || rec.InsuranceBuffer >= insTarget {
		half := rawIns / 2
		rawTre += half
		rawBel += rawIns - half
		rawIns = 0
	} else if rec.InsuranceBuffer+rawIns > insTarget {
		needed := insTarget - rec.InsuranceBuffer
		overflowAmt := rawIns - needed
		half := overflowAmt / 2
		rawIns = needed
		rawTre += half
		rawBel += overflowAmt - half
	}
	rec.InsuranceBuffer += rawIns

	// Creator receives 10% only if >=1 Milestone is unlocked; otherwise redirected to Believer Yield.
	if !creatorHasMilestone {
		rawBel += rawCre
		rawCre = 0
	}

	chain.Emit("PerpFeeRouted", "launchID", launchID, "total", strconv.FormatInt(totalFee, 10), "ins", strconv.FormatInt(rawIns, 10))
	return rawIns, rawTre, rawBel, rawCre
}

// ProposeIsolatedLending validates strict isolated LTV/liquidation bounds before proposing an AstroLending pool.
func ProposeIsolatedLending(cur realm, launchID, borrowAssetKey string, maxLTVBps, liqThresholdBps, debtCeilingQuote int64) string {
	requireAdmin(cur)
	if lendingAdapter == nil {
		panic("perp_gate: lending adapter not configured")
	}
	rec := getRecord(launchID)
	cfg := astroiface.IsolatedLendingConfig{
		CollateralTokenKey: rec.TokenKey,
		BorrowAssetKey:     borrowAssetKey,
		MaxLTVBps:          maxLTVBps,
		LiqThresholdBps:    liqThresholdBps,
		DebtCeilingQuote:   debtCeilingQuote,
		IsolatedOnly:       true,
	}
	if err := astroiface.ValidateIsolatedLendingConfig(cfg); err != nil {
		panic(err.Error())
	}
	id, err := lendingAdapter.ProposeIsolatedMarket(cfg, cur)
	if err != nil {
		panic("perp_gate: ProposeIsolatedMarket failed: " + err.Error())
	}
	rec.LendingID = id
	chain.Emit("IsolatedLendingProposed", "launchID", launchID, "lendingID", id)
	return id
}

func Inited() bool {
	return inited
}

func MarketState(launchID string) (perpID string, oiCap, insuranceBuf int64, reduceOnly bool) {
	requireInit()
	rec := getRecord(launchID)
	return rec.PerpID, rec.CurrentOICap, rec.InsuranceBuffer, rec.ReduceOnly
}

func Render(path string) string {
	_ = path
	if !inited {
		return "# Astro Fun Micro-Perp Gate\n\n> Not initialized.\n"
	}
	out := "# Astro Fun Micro-Perp & Lending Gate\n\n- Graduated Tokens: `" + strconv.Itoa(markets.Size()) + "`\n\n"
	markets.Iterate("", "", func(key string, value any) bool {
		m := value.(*MarketRecord)
		out += "- **" + key + "**: perp=`" + m.PerpID + "` oiCap=`" + strconv.FormatInt(m.CurrentOICap, 10) +
			"` insBuf=`" + strconv.FormatInt(m.InsuranceBuffer, 10) + "` reduceOnly=`" + strconv.FormatBool(m.ReduceOnly) + "`\n"
		return false
	})
	return out
}

func resetForTest() {
	inited = false
	oracleAdapter = nil
	lockAdapter = nil
	perpAdapter = nil
	lendingAdapter = nil
	marginAssetKey = ""
	gateParams = perprisk.GateParams{}
	markets = avl.Tree{}
}
