// Package adp_perp_lp bridges AstroLend to AstroPerpetual (lp_vault + engine),
// providing AssetAdapter custody for sALP (Senior LP) and ALP (Junior LP) tokens
// alongside a real-time NAV PriceOracle ("perp_nav_v2") accounting for net trader uPnL,
// LP exit fee, tranche haircut, and USDC/USD depeg guard.
//
// Critical Invariant: adp_perp_lp NEVER mints sALP/ALP directly; it receives shares
// strictly via TransferFrom so lp_vault.LastDepositTime(selfAddr) stays 0 permanently
// and liquidations/withdrawals can NEVER be stalled by cooldown.
package adp_perp_lp_v2

import (
	"chain"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-astro000/astrooracle/types_v2"
	"gno.land/p/nym-astro000/astrolend_beta/fp"
	"gno.land/p/nym-astro000/astrolend_beta/interfaces"
	"gno.land/p/nym-astro000/astrolend_beta/types"
	perpmath "gno.land/p/nym-astro000/astroperp_v2/math"
	perptypes "gno.land/p/nym-astro000/astroperp_v2/types"
	"gno.land/r/nym-astro000/astrooracle/oracle_v3"
	"gno.land/r/nym-astro000/astrolend_beta/core_v1"
	"gno.land/r/nym-astro000/astrolend_beta/oracle_adapter_v3"
	"gno.land/r/nym-astro000/astroperp_v2/engine"
	"gno.land/r/nym-astro000/astroperp_v2/lp_vault"
)

const (
	DefaultFallbackAdminPath   = "gno.land/r/nym-astro000/astrolend_beta/governance"
	DefaultGovernanceTimelock  = int64(86_400)
	DefaultPerpMarkAge         = int64(300)   // max age for live open-interest mark lookup (5 min)
	DefaultPerpNavSkewSec      = int64(300)   // max cross-leg skew for ratio perp mark lookup (5 min)
	MaxPerpNavSkewSec          = int64(1_800) // 30m ceiling
	DefaultSeniorHaircut       = uint64(0)    // 0% extra haircut on Senior sALP (after 0.2% exit fee)
	DefaultJuniorHaircut       = uint64(500)  // 5.00% extra safety haircut on Junior ALP
	MaxHaircutBps              = uint64(2_000) // 20.00% ceiling
	DefaultDepegFeedID         = "USDC/USD"
	DefaultMinGuardUSD8        = uint64(98_500_000) // $0.985 floor
	maxInt64                   = uint64(1<<63 - 1)
)

var (
	ErrCooldownActive  = errors.New("adp_perp_lp_v2: lp withdraw cooldown still active on owner")
	ErrUnpaidClaims    = errors.New("adp_perp_lp_v2: lp_vault has unpaid trader profit claims")
	ErrVaultPaused     = errors.New("adp_perp_lp_v2: astroperp lp_vault or adapter paused")
	ErrInvalidTranche  = errors.New("adp_perp_lp_v2: unknown perpetual LP feed")
)

type perpLPAdapter struct {
	senior bool
}

type perpNavOracle struct{}

var (
	selfAddr           address
	admin              address
	pendingAdmin       address
	guardian           address
	coreAddr           address
	paused             bool
	perpMarkMaxAgeSec  int64
	perpNavLegSkewSec  int64
	seniorHaircutBps   uint64
	juniorHaircutBps   uint64
	depegGuardFeedID   string
	minDepegGuard8     uint64
	trackedPerpMarkets []string

	hasPendingCore     bool
	pendingCoreAddr    address
	pendingCoreValidAt int64

	hasPendingHaircuts     bool
	pendingSeniorHaircut   uint64
	pendingJuniorHaircut   uint64
	pendingMarkMaxAgeSec   int64
	pendingHaircutsValidAt int64
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() || deployer == selfAddr {
		deployer = chain.PackageAddress(DefaultFallbackAdminPath)
	}
	admin = deployer
	guardian = deployer
	coreAddr = core_v1.Address()
	perpMarkMaxAgeSec = DefaultPerpMarkAge
	perpNavLegSkewSec = DefaultPerpNavSkewSec
	seniorHaircutBps = DefaultSeniorHaircut
	juniorHaircutBps = DefaultJuniorHaircut
	depegGuardFeedID = DefaultDepegFeedID
	minDepegGuard8 = DefaultMinGuardUSD8
	trackedPerpMarkets = []string{"BTC-USD", "ETH-USD", "ATOM-USD", "GNOT-USD", "ETH-BTC", "GNOT-ATOM", "BTC-GNOT"}
}

func rejectUnexpectedSend(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic(types.ErrInvalidAmount)
	}
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func assertAdminOrGuardian(cur realm) {
	c := cur.Previous().Address()
	if c != admin && c != guardian {
		panic(types.ErrUnauthorized)
	}
}

func Address() address          { return selfAddr }
func Admin() address            { return admin }
func PendingAdmin() address     { return pendingAdmin }
func IsPaused() bool            { return paused }
func DepegGuardFeedID() string  { return depegGuardFeedID }

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !candidate.IsValid() || candidate == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = candidate
	chain.Emit("AdminProposed", "admin", admin.String(), "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
	rejectUnexpectedSend(cur)
	if !pendingAdmin.IsValid() || cur.Previous().Address() != pendingAdmin {
		panic(types.ErrUnauthorized)
	}
	prev := admin
	admin = pendingAdmin
	pendingAdmin = ""
	chain.Emit("AdminTransferred", "from", prev.String(), "to", admin.String())
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	pendingAdmin = ""
}

func SetGuardian(cur realm, g address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !g.IsValid() || g == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	guardian = g
}

func SetPaused(cur realm, p bool) {
	rejectUnexpectedSend(cur)
	if !p {
		assertAdmin(cur)
	} else {
		assertAdminOrGuardian(cur)
	}
	paused = p
	chain.Emit("PerpAdapterPaused", "paused", strconv.FormatBool(p))
}

func SetPerpNavSkewSec(cur realm, skewSec int64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if skewSec < 10 || skewSec > MaxPerpNavSkewSec {
		panic(types.ErrInvalidConfig)
	}
	perpNavLegSkewSec = skewSec
}

func hasEscrowedLP() bool {
	return lp_vault.SeniorBalanceOf(selfAddr) > 0 || lp_vault.BalanceOf(selfAddr) > 0
}

func SetCoreAddress(cur realm, addr address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !addr.IsValid() || addr == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	if hasEscrowedLP() {
		panic(types.ErrInvalidConfig)
	}
	if addr != coreAddr {
		panic(types.ErrTimelockNotElapsed)
	}
}

func ProposeCoreAddress(cur realm, addr address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !addr.IsValid() || addr == selfAddr || hasEscrowedLP() {
		panic(types.ErrInvalidConfig)
	}
	hasPendingCore = true
	pendingCoreAddr = addr
	pendingCoreValidAt = time.Now().Unix() + DefaultGovernanceTimelock
}

func AcceptCoreAddress(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if hasEscrowedLP() {
		panic(types.ErrInvalidConfig)
	}
	if !hasPendingCore || time.Now().Unix() < pendingCoreValidAt {
		panic(types.ErrTimelockNotElapsed)
	}
	coreAddr = pendingCoreAddr
	hasPendingCore = false
	pendingCoreAddr = ""
}

func CancelPendingCoreAddress(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	hasPendingCore = false
	pendingCoreAddr = ""
}

func SetHaircuts(cur realm, srBps, jrBps uint64, maxMarkAgeSec int64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if srBps > MaxHaircutBps || jrBps > MaxHaircutBps || maxMarkAgeSec <= 0 {
		panic(types.ErrInvalidConfig)
	}
	if hasEscrowedLP() {
		panic(types.ErrTimelockNotElapsed)
	}
	seniorHaircutBps = srBps
	juniorHaircutBps = jrBps
	perpMarkMaxAgeSec = maxMarkAgeSec
}

func ProposeHaircuts(cur realm, srBps, jrBps uint64, maxMarkAgeSec int64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if srBps > MaxHaircutBps || jrBps > MaxHaircutBps || maxMarkAgeSec <= 0 {
		panic(types.ErrInvalidConfig)
	}
	hasPendingHaircuts = true
	pendingSeniorHaircut = srBps
	pendingJuniorHaircut = jrBps
	pendingMarkMaxAgeSec = maxMarkAgeSec
	pendingHaircutsValidAt = time.Now().Unix() + DefaultGovernanceTimelock
}

func AcceptHaircuts(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !hasPendingHaircuts || time.Now().Unix() < pendingHaircutsValidAt {
		panic(types.ErrTimelockNotElapsed)
	}
	seniorHaircutBps = pendingSeniorHaircut
	juniorHaircutBps = pendingJuniorHaircut
	perpMarkMaxAgeSec = pendingMarkMaxAgeSec
	hasPendingHaircuts = false
}

func CancelPendingHaircuts(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	hasPendingHaircuts = false
}

func SetDepegGuard(cur realm, guardFeedID string, minGuardUSD8 uint64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if guardFeedID == "" || minGuardUSD8 == 0 || minGuardUSD8 > fp.PriceScale {
		panic(types.ErrInvalidConfig)
	}
	depegGuardFeedID = guardFeedID
	minDepegGuard8 = minGuardUSD8
}

func SetTrackedMarketsCSV(cur realm, csv string) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	seen := make(map[string]bool)
	var next []string
	for _, part := range strings.Split(csv, ",") {
		m := strings.TrimSpace(part)
		if m != "" && !seen[m] {
			if _, _, ok := engine.GetMarket(m); !ok {
				panic(types.ErrInvalidConfig)
			}
			seen[m] = true
			next = append(next, m)
		}
	}
	if len(next) == 0 || len(next) < engine.MarketCount() {
		panic(types.ErrInvalidConfig)
	}
	trackedPerpMarkets = next
}

// SeniorAdapterHandle returns the interfaces.AssetAdapter handle for "salp_v2".
func SeniorAdapterHandle() interfaces.AssetAdapter { return &perpLPAdapter{senior: true} }

// JuniorAdapterHandle returns the interfaces.AssetAdapter handle for "alp_v2".
func JuniorAdapterHandle() interfaces.AssetAdapter { return &perpLPAdapter{senior: false} }

// OracleHandle returns the interfaces.PriceOracle handle ("perp_nav_v2").
func OracleHandle() interfaces.PriceOracle { return &perpNavOracle{} }

// RegisterInCore registers "salp_v2", "alp_v2", and "perp_nav_v2" in core_v1.
func RegisterInCore(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	core_v1.RegisterAssetAdapter(cross(cur), "salp_v2", SeniorAdapterHandle())
	core_v1.RegisterAssetAdapter(cross(cur), "alp_v2", JuniorAdapterHandle())
	core_v1.RegisterOracle(cross(cur), "perp_nav_v2", OracleHandle())
}

// ---------------------------------------------------------------- AssetAdapter ("salp_v2" & "alp_v2")

func (a *perpLPAdapter) AssetID() string {
	if a.senior {
		return "salp_v2"
	}
	return "alp_v2"
}

func (a *perpLPAdapter) Decimals() uint8 { return 6 }

func (a *perpLPAdapter) BalanceOf(owner address) uint64 {
	target := owner
	// core_v1 tracks escrow on coreAddr, while adp_perp_lp custodies physical LP shares on selfAddr.
	if owner == coreAddr {
		target = selfAddr
	}
	var bal int64
	if a.senior {
		bal = lp_vault.SeniorBalanceOf(target)
	} else {
		bal = lp_vault.BalanceOf(target)
	}
	if bal <= 0 {
		return 0
	}
	return uint64(bal)
}

func (a *perpLPAdapter) ValidateTransferable(owner address, amount uint64) error {
	if paused || lp_vault.IsPaused() {
		return ErrVaultPaused
	}
	if amount == 0 || amount > maxInt64 || !owner.IsValid() {
		return types.ErrInvalidAmount
	}
	if lp_vault.TotalUnpaidClaimsAusdc() > lp_vault.ClaimableAusdc() {
		return ErrUnpaidClaims
	}
	var bal int64
	var lastDep int64
	var cd int64
	if a.senior {
		bal = lp_vault.SeniorBalanceOf(owner)
		lastDep = lp_vault.SeniorLastDepositTime(owner)
		cd = lp_vault.SeniorWithdrawCooldownSec()
	} else {
		bal = lp_vault.BalanceOf(owner)
		lastDep = lp_vault.LastDepositTime(owner)
		cd = lp_vault.WithdrawCooldownSec()
	}
	if bal < int64(amount) {
		return types.ErrInsufficientLiq
	}
	if cd > 0 && lastDep > 0 && time.Now().Unix() < lastDep+cd {
		return ErrCooldownActive
	}
	return nil
}

func mustInt64(v uint64) int64 {
	if v > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	return int64(v)
}

func (a *perpLPAdapter) TransferIn(cur realm, from address, amount uint64, _ string) error {
	if cur.Previous().Address() != coreAddr {
		return types.ErrUnauthorized
	}
	if err := a.ValidateTransferable(from, amount); err != nil {
		return err
	}
	amt64 := mustInt64(amount)
	if a.senior {
		lp_vault.SeniorTransferFrom(cross(cur), from, selfAddr, amt64)
	} else {
		lp_vault.TransferFrom(cross(cur), from, selfAddr, amt64)
	}
	return nil
}

func (a *perpLPAdapter) TransferOut(cur realm, to address, amount uint64, _ string) error {
	if cur.Previous().Address() != coreAddr {
		return types.ErrUnauthorized
	}
	if amount == 0 || !to.IsValid() || to == selfAddr {
		return types.ErrInvalidAmount
	}
	amt64 := mustInt64(amount)
	if a.senior {
		lp_vault.SeniorTransfer(cross(cur), to, amt64)
	} else {
		lp_vault.Transfer(cross(cur), to, amt64)
	}
	return nil
}

// ---------------------------------------------------------------- Live Perp NAV Oracle ("perp_nav_v2")

func computeNetTraderUPnLUSD() (types_v2.I128, bool) {
	return computeNetTraderUPnLUSDWithAge(perpMarkMaxAgeSec)
}

func computeNetTraderUPnLUSDWithAge(maxAgeSec int64) (types_v2.I128, bool) {
	if len(trackedPerpMarkets) < engine.MarketCount() {
		return types_v2.I128{}, false
	}
	effAge := maxAgeSec
	if effAge <= 0 {
		effAge = perpMarkMaxAgeSec
	}
	var netUPnL types_v2.I128
	for _, mID := range trackedPerpMarkets {
		cfg, st, ok := engine.GetMarket(mID)
		if !ok || (st.LongSizeUSD == 0 && st.ShortSizeUSD == 0) {
			continue
		}
		basePD, err := oracle_v3.GetPriceStrict(cfg.FeedID, effAge)
		if err != nil || basePD.Price == 0 {
			return types_v2.I128{}, false
		}
		markPrice := basePD.Price
		if cfg.IsRatio() {
			quotePD, qErr := oracle_v3.GetPriceStrict(cfg.QuoteFeedID, effAge)
			if qErr != nil || quotePD.Price == 0 {
				return types_v2.I128{}, false
			}
			rPx, _, rOk := perpmath.ComputeRatioPrice(basePD.Price, basePD.Timestamp, quotePD.Price, quotePD.Timestamp, perpNavLegSkewSec)
			if !rOk {
				return types_v2.I128{}, false
			}
			markPrice = rPx
		}
		mktUPnL, okM := perpmath.MarketNetTraderUPnLUSD(st, markPrice)
		if !okM {
			return types_v2.I128{}, false
		}
		// Never subtract one market's trader loss against another market's winning OI.
		if mktUPnL.IsNeg() {
			continue
		}
		next, okAdd := netUPnL.Add(mktUPnL)
		if !okAdd {
			return types_v2.I128{}, false
		}
		netUPnL = next
	}
	return netUPnL, true
}

func quoteTrancheBaseUSD8Detailed(isSenior bool, usdcUSD8 uint64, applyHaircutAndFee bool, maxAgeSec int64) (nav uint64, oracleOk bool, zeroEquity bool) {
	burnUPnL, okU := computeNetTraderUPnLUSDWithAge(maxAgeSec)
	if !okU {
		return 0, false, false
	}
	srEqUSD, jrEqUSD := lp_vault.TrancheEquitiesUSD(burnUPnL)
	var eqUSD uint64
	var totSupply int64
	var haircutBps uint64
	if isSenior {
		eqUSD = srEqUSD
		totSupply = lp_vault.SeniorTotalSupply()
		haircutBps = seniorHaircutBps
	} else {
		eqUSD = jrEqUSD
		totSupply = lp_vault.TotalSupply()
		haircutBps = juniorHaircutBps
	}
	if totSupply <= 0 {
		return 0, true, false
	}
	if eqUSD == 0 {
		return 0, true, true
	}
	val, ok := fp.MulDivDown(eqUSD, 1_000_000, uint64(totSupply))
	if !ok {
		return 0, false, false
	}
	if val == 0 {
		return 0, true, true
	}
	if applyHaircutAndFee {
		exitFeeBps := lp_vault.LPFeeBps()
		if exitFeeBps >= fp.BpsScale {
			return 0, true, true
		}
		val, ok = fp.MulDivDown(val, fp.BpsScale-exitFeeBps, fp.BpsScale)
		if !ok {
			return 0, false, false
		}
		val, ok = fp.MulDivDown(val, fp.BpsScale-haircutBps, fp.BpsScale)
		if !ok {
			return 0, false, false
		}
		if val == 0 {
			return 0, true, true
		}
	}
	if usdcUSD8 > 0 && usdcUSD8 < fp.PriceScale {
		val, ok = fp.MulDivDown(val, usdcUSD8, fp.PriceScale)
		if !ok {
			return 0, false, false
		}
		if val == 0 {
			return 0, true, true
		}
	}
	return val, true, false
}

func quoteTrancheBaseUSD8(isSenior bool, usdcUSD8 uint64, applyHaircutAndFee bool) (uint64, bool) {
	nav, ok, zero := quoteTrancheBaseUSD8Detailed(isSenior, usdcUSD8, applyHaircutAndFee, perpMarkMaxAgeSec)
	return nav, ok && !zero && nav > 0
}

func quoteTrancheBaseUSD8WithAge(isSenior bool, usdcUSD8 uint64, applyHaircutAndFee bool, maxAgeSec int64) (uint64, bool) {
	nav, ok, zero := quoteTrancheBaseUSD8Detailed(isSenior, usdcUSD8, applyHaircutAndFee, maxAgeSec)
	return nav, ok && !zero && nav > 0
}

// QuoteTrancheRawNavUSD8 returns raw gross NAV per share (1e8 USD, pre-exitFee/haircut) for buy/mint-side pricing.
func QuoteTrancheRawNavUSD8(isSenior bool, usdcUSD8 uint64) (uint64, bool) {
	return quoteTrancheBaseUSD8(isSenior, usdcUSD8, false)
}

// QuoteTrancheRawNavUSD8WithMaxAge enforces an explicit max perp-mark staleness window (e.g. 45s for swap_desk_v2).
func QuoteTrancheRawNavUSD8WithMaxAge(isSenior bool, usdcUSD8 uint64, maxAgeSec int64) (uint64, bool) {
	return quoteTrancheBaseUSD8WithAge(isSenior, usdcUSD8, false, maxAgeSec)
}

// QuoteTrancheNavUSD8 returns live liquidation-adjusted NAV per share (1e8 USD per 1 sALP/ALP token).
func QuoteTrancheNavUSD8(isSenior bool, usdcUSD8 uint64) (uint64, bool) {
	return quoteTrancheBaseUSD8(isSenior, usdcUSD8, true)
}

// QuoteTrancheNavUSD8WithMaxAge enforces an explicit max perp-mark staleness window on sell/liquidation NAV.
func QuoteTrancheNavUSD8WithMaxAge(isSenior bool, usdcUSD8 uint64, maxAgeSec int64) (uint64, bool) {
	return quoteTrancheBaseUSD8WithAge(isSenior, usdcUSD8, true, maxAgeSec)
}

func isPerpFeed(feedID string) bool {
	return feedID == "SALP/USD" || feedID == "ALP/USD"
}

func splitObsPair(packedObs string) (string, string) {
	idx := strings.Index(packedObs, "||")
	if idx < 0 {
		return packedObs, ""
	}
	return packedObs[:idx], packedObs[idx+2:]
}

func (o *perpNavOracle) resolveGuardUSD8(cur realm, guardObs string) (uint64, bool) {
	if depegGuardFeedID == "" {
		return fp.PriceScale, true
	}
	gp, ok := oracle_adapter_v3.VerifyFreshSingleFeed(cross(cur), depegGuardFeedID, guardObs, 0)
	if !ok || gp == 0 {
		return 0, false
	}
	// Do NOT fail GetPriceUSD8 on USDC depeg (< minDepegGuard8): return discounted gp so liquidations
	// never freeze, while IsSafeMode blocks new borrows/leverage/withdrawCollateral.
	return gp, true
}

// parseGuardAndKeyedFeeds parses "guardObs;FEED1=obs1;FEED2=obs2" and refreshes supplied perp feeds (PRP-C2).
func (o *perpNavOracle) parseGuardAndRefreshFeeds(cur realm, obs string) (string, bool) {
	if !strings.Contains(obs, ";") {
		return obs, true
	}
	parts := strings.Split(obs, ";")
	guardObs := parts[0]
	for i := 1; i < len(parts); i++ {
		item := strings.TrimSpace(parts[i])
		if item == "" {
			continue
		}
		eq := strings.Index(item, "=")
		if eq <= 0 || eq >= len(item)-1 {
			return "", false
		}
		feed := strings.TrimSpace(item[:eq])
		rawObs := strings.TrimSpace(item[eq+1:])
		if feed == "" || rawObs == "" {
			return "", false
		}
		if _, ok := oracle_adapter_v3.VerifyFreshSingleFeed(cross(cur), feed, rawObs, perpMarkMaxAgeSec); !ok {
			return "", false
		}
	}
	return guardObs, true
}

// resolvePerpTrancheUSD8 keeps GetPriceUSD8 live during adapter pause (PRP-H5) and NEVER
// returns 1 when oracleOk is false (PRP-C1). Collateral haircut applies only when applyHaircut == true.
func (o *perpNavOracle) resolvePerpTrancheUSD8(cur realm, feedID, obs string, applyHaircut bool) (uint64, bool) {
	guardObs, okFeeds := o.parseGuardAndRefreshFeeds(cur, obs)
	if !okFeeds {
		return 0, false
	}
	gp, gOk := o.resolveGuardUSD8(cur, guardObs)
	if !gOk {
		return 0, false
	}
	isSenior := feedID == "SALP/USD"
	nav, oracleOk, zeroEquity := quoteTrancheBaseUSD8Detailed(isSenior, gp, applyHaircut, perpMarkMaxAgeSec)
	if !oracleOk {
		return 0, false
	}
	if nav > 0 && !zeroEquity {
		return nav, true
	}
	// Only when oracleOk == true and equity is genuinely wiped out (zeroEquity) may liquidation floor at 1e-8 USD.
	var totSup int64
	if isSenior {
		totSup = lp_vault.SeniorTotalSupply()
	} else {
		totSup = lp_vault.TotalSupply()
	}
	if totSup > 0 && zeroEquity {
		return 1, true
	}
	return 0, false
}

func (o *perpNavOracle) GetPriceUSD8(cur realm, collFeedID, loanFeedID, packedObs string) (uint64, uint64, bool) {
	if !isPerpFeed(collFeedID) && !isPerpFeed(loanFeedID) {
		return oracle_adapter_v3.OracleHandle().GetPriceUSD8(cross(cur), collFeedID, loanFeedID, packedObs)
	}
	collObs, loanObs := splitObsPair(packedObs)

	var collUSD8, loanUSD8 uint64
	if isPerpFeed(collFeedID) {
		nav, ok := o.resolvePerpTrancheUSD8(cur, collFeedID, collObs, true)
		if !ok {
			return 0, 0, false
		}
		collUSD8 = nav
	} else {
		c, ok := oracle_adapter_v3.VerifyFreshSingleFeed(cross(cur), collFeedID, collObs, 0)
		if !ok || c == 0 {
			return 0, 0, false
		}
		collUSD8 = c
	}

	if isPerpFeed(loanFeedID) {
		nav, ok := o.resolvePerpTrancheUSD8(cur, loanFeedID, loanObs, false)
		if !ok {
			return 0, 0, false
		}
		loanUSD8 = nav
	} else {
		l, ok := oracle_adapter_v3.VerifyFreshSingleFeed(cross(cur), loanFeedID, loanObs, 0)
		if !ok || l == 0 {
			return 0, 0, false
		}
		loanUSD8 = l
	}

	return collUSD8, loanUSD8, true
}

func (o *perpNavOracle) GetPriceReadOnly(collFeedID, loanFeedID string) (uint64, uint64, bool) {
	base := oracle_adapter_v3.OracleHandle()
	if !isPerpFeed(collFeedID) && !isPerpFeed(loanFeedID) {
		return base.GetPriceReadOnly(collFeedID, loanFeedID)
	}
	gp := fp.PriceScale
	var guardStale bool
	if depegGuardFeedID != "" {
		g, _, st := base.GetPriceReadOnly(depegGuardFeedID, depegGuardFeedID)
		gp = g
		guardStale = st || (minDepegGuard8 > 0 && gp < minDepegGuard8)
	}

	var cUSD8, lUSD8 uint64
	var cStale, lStale bool
	if isPerpFeed(collFeedID) {
		nav, ok := QuoteTrancheNavUSD8(collFeedID == "SALP/USD", gp)
		cUSD8 = nav
		cStale = paused || lp_vault.IsPaused() || guardStale || !ok || lp_vault.TotalUnpaidClaimsAusdc() > lp_vault.ClaimableAusdc()
	} else {
		c, _, st := base.GetPriceReadOnly(collFeedID, collFeedID)
		cUSD8 = c
		cStale = st
	}
	if isPerpFeed(loanFeedID) {
		nav, ok := QuoteTrancheNavUSD8(loanFeedID == "SALP/USD", gp)
		lUSD8 = nav
		lStale = paused || lp_vault.IsPaused() || guardStale || !ok || lp_vault.TotalUnpaidClaimsAusdc() > lp_vault.ClaimableAusdc()
	} else {
		_, l, st := base.GetPriceReadOnly(loanFeedID, loanFeedID)
		lUSD8 = l
		lStale = st
	}
	return cUSD8, lUSD8, cStale || lStale
}

func (o *perpNavOracle) AssertBridgeHealthy(reserveID string) {
	oracle_adapter_v3.OracleHandle().AssertBridgeHealthy(reserveID)
}

func (o *perpNavOracle) IsSafeMode(feedID string) bool {
	if paused {
		return true
	}
	base := oracle_adapter_v3.OracleHandle()
	if !isPerpFeed(feedID) {
		return base.IsSafeMode(feedID)
	}
	if lp_vault.IsPaused() || lp_vault.IsCloseOnly() || engine.IsPaused() || lp_vault.TotalUnpaidClaimsAusdc() > lp_vault.ClaimableAusdc() {
		return true
	}
	if depegGuardFeedID != "" {
		if base.IsSafeMode(depegGuardFeedID) {
			return true
		}
		g, _, st := base.GetPriceReadOnly(depegGuardFeedID, depegGuardFeedID)
		if st || g == 0 || (minDepegGuard8 > 0 && g < minDepegGuard8) {
			return true
		}
	}
	burnUPnL, okU := computeNetTraderUPnLUSD()
	if !okU {
		return true
	}
	srEq, jrEq := lp_vault.TrancheEquitiesUSD(burnUPnL)
	totEq := srEq + jrEq
	if totEq == 0 {
		return true
	}
	minJrBps := lp_vault.MinJuniorRatioBps()
	if jrRatio, okR := fp.MulDivDown(jrEq, fp.BpsScale, totEq); !okR || jrRatio <= minJrBps+200 {
		return true
	}
	if feedID == "SALP/USD" {
		return lp_vault.SeniorTotalSupply() <= 0
	}
	return lp_vault.TotalSupply() <= 0
}

func CheckInvariants() error {
	if !coreAddr.IsValid() || depegGuardFeedID == "" {
		return errors.New("adp_perp_lp_v2 invariant: invalid config")
	}
	if len(trackedPerpMarkets) < engine.MarketCount() {
		return errors.New("adp_perp_lp_v2 invariant: untracked perp markets")
	}
	if lp_vault.SeniorBalanceOf(selfAddr) < 0 || lp_vault.BalanceOf(selfAddr) < 0 {
		return errors.New("adp_perp_lp_v2 invariant: negative lp escrow balance")
	}
	return nil
}

// Keep unused types_v2 import check cleanly satisfied.
var _ = perptypes.TrancheSenior

func ExportPerpAdapterJSON() string {
	o := &perpNavOracle{}
	salpNav, salpOk := QuoteTrancheNavUSD8(true, fp.PriceScale)
	alpNav, alpOk := QuoteTrancheNavUSD8(false, fp.PriceScale)
	return `{"paused":` + strconv.FormatBool(paused) +
		`,"vault_paused":` + strconv.FormatBool(lp_vault.IsPaused()) +
		`,"salp_nav_usd8":` + strconv.FormatUint(salpNav, 10) +
		`,"alp_nav_usd8":` + strconv.FormatUint(alpNav, 10) +
		`,"salp_valid":` + strconv.FormatBool(salpOk) +
		`,"alp_valid":` + strconv.FormatBool(alpOk) +
		`,"salp_safe_mode":` + strconv.FormatBool(o.IsSafeMode("SALP/USD")) +
		`,"alp_safe_mode":` + strconv.FormatBool(o.IsSafeMode("ALP/USD")) +
		`,"senior_haircut_bps":` + strconv.FormatUint(seniorHaircutBps, 10) +
		`,"junior_haircut_bps":` + strconv.FormatUint(juniorHaircutBps, 10) +
		`,"senior_cooldown_sec":` + strconv.FormatInt(lp_vault.SeniorWithdrawCooldownSec(), 10) +
		`,"junior_cooldown_sec":` + strconv.FormatInt(lp_vault.WithdrawCooldownSec(), 10) +
		`,"escrow_salp":` + strconv.FormatInt(lp_vault.SeniorBalanceOf(selfAddr), 10) +
		`,"escrow_alp":` + strconv.FormatInt(lp_vault.BalanceOf(selfAddr), 10) + `}`
}

func Render(_ string) string {
	salpNav, _ := QuoteTrancheNavUSD8(true, fp.PriceScale)
	alpNav, _ := QuoteTrancheNavUSD8(false, fp.PriceScale)
	return "# AstroLend × AstroPerp LP Adapter (`adp_perp_lp`)\n\n" +
		"- **sALP NAV (USD8)**: `" + strconv.FormatUint(salpNav, 10) + "`\n" +
		"- **ALP NAV (USD8)**: `" + strconv.FormatUint(alpNav, 10) + "`\n" +
		"- **Escrowed sALP**: `" + strconv.FormatInt(lp_vault.SeniorBalanceOf(selfAddr), 10) + "`\n" +
		"- **Escrowed ALP**: `" + strconv.FormatInt(lp_vault.BalanceOf(selfAddr), 10) + "`\n"
}
