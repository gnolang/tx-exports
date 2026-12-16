// Package adp_perp_lp bridges AstroLend to AstroPerpetual (lp_vault + engine),
// providing AssetAdapter custody for sALP (Senior LP) and ALP (Junior LP) tokens
// alongside a real-time NAV PriceOracle ("perp_nav_v1") accounting for net trader uPnL,
// LP exit fee, tranche haircut, and USDC/USD depeg guard.
//
// Critical Invariant: adp_perp_lp NEVER mints sALP/ALP directly; it receives shares
// strictly via TransferFrom so lp_vault.LastDepositTime(selfAddr) stays 0 permanently
// and liquidations/withdrawals can NEVER be stalled by cooldown.
package adp_perp_lp

import (
	"chain"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/interfaces"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/types"
	perpmath "gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/math"
	perptypes "gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/oracle_v2"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/core_v1"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/oracle_adapter"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/engine"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/lp_vault"
)

const (
	DefaultInitialAdmin  = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	DefaultPerpMarkAge   = int64(300)     // max age for live open-interest mark lookup (5 min)
	DefaultPerpNavSkewSec = int64(300)    // max cross-leg skew for ratio perp mark lookup (5 min)
	MaxPerpNavSkewSec    = int64(1_800)   // 30m ceiling
	DefaultSeniorHaircut = uint64(0)      // 0% extra haircut on Senior sALP (after 0.2% exit fee)
	DefaultJuniorHaircut = uint64(200)    // 2.00% extra safety haircut on Junior ALP
	MaxHaircutBps        = uint64(2_000)  // 20.00% ceiling
	DefaultDepegFeedID   = "USDC/USD"
	DefaultMinGuardUSD8  = uint64(98_500_000) // $0.985 floor
	maxInt64             = uint64(1<<63 - 1)
)

var (
	ErrCooldownActive  = errors.New("adp_perp_lp: lp withdraw cooldown still active on owner")
	ErrUnpaidClaims    = errors.New("adp_perp_lp: lp_vault has unpaid trader profit claims")
	ErrVaultPaused     = errors.New("adp_perp_lp: astroperp lp_vault or adapter paused")
	ErrInvalidTranche  = errors.New("adp_perp_lp: unknown perpetual LP feed")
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
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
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
	if !candidate.IsValid() || candidate == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = candidate
	chain.Emit("AdminProposed", "admin", admin.String(), "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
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
	pendingAdmin = ""
}

func SetGuardian(cur realm, g address) {
	assertAdmin(cur)
	if !g.IsValid() {
		panic(types.ErrInvalidConfig)
	}
	guardian = g
}

func SetPaused(cur realm, p bool) {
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
	if skewSec < 10 || skewSec > MaxPerpNavSkewSec {
		panic(types.ErrInvalidConfig)
	}
	perpNavLegSkewSec = skewSec
}

func SetCoreAddress(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic(types.ErrInvalidConfig)
	}
	coreAddr = addr
}

func SetHaircuts(cur realm, srBps, jrBps uint64, maxMarkAgeSec int64) {
	assertAdmin(cur)
	if srBps > MaxHaircutBps || jrBps > MaxHaircutBps || maxMarkAgeSec <= 0 {
		panic(types.ErrInvalidConfig)
	}
	seniorHaircutBps = srBps
	juniorHaircutBps = jrBps
	perpMarkMaxAgeSec = maxMarkAgeSec
}

func SetDepegGuard(cur realm, guardFeedID string, minGuardUSD8 uint64) {
	assertAdmin(cur)
	depegGuardFeedID = guardFeedID
	minDepegGuard8 = minGuardUSD8
}

func SetTrackedMarketsCSV(cur realm, csv string) {
	assertAdmin(cur)
	var next []string
	for _, part := range strings.Split(csv, ",") {
		m := strings.TrimSpace(part)
		if m != "" {
			next = append(next, m)
		}
	}
	trackedPerpMarkets = next
}

// SeniorAdapterHandle returns the interfaces.AssetAdapter handle for "salp".
func SeniorAdapterHandle() interfaces.AssetAdapter { return &perpLPAdapter{senior: true} }

// JuniorAdapterHandle returns the interfaces.AssetAdapter handle for "alp".
func JuniorAdapterHandle() interfaces.AssetAdapter { return &perpLPAdapter{senior: false} }

// OracleHandle returns the interfaces.PriceOracle handle ("perp_nav_v1").
func OracleHandle() interfaces.PriceOracle { return &perpNavOracle{} }

// RegisterInCore registers "salp", "alp", and "perp_nav_v1" in core_v1.
func RegisterInCore(cur realm) {
	assertAdmin(cur)
	core_v1.RegisterAssetAdapter(cross(cur), "salp", SeniorAdapterHandle())
	core_v1.RegisterAssetAdapter(cross(cur), "alp", JuniorAdapterHandle())
	core_v1.RegisterOracle(cross(cur), "perp_nav_v1", OracleHandle())
}

// ---------------------------------------------------------------- AssetAdapter ("salp" & "alp")

func (a *perpLPAdapter) AssetID() string {
	if a.senior {
		return "salp"
	}
	return "alp"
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
	if paused {
		return ErrVaultPaused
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

// ---------------------------------------------------------------- Live Perp NAV Oracle ("perp_nav_v1")

func computeNetTraderUPnLUSD() (types_v2.I128, bool) {
	var netUPnL types_v2.I128
	for _, mID := range trackedPerpMarkets {
		cfg, st, ok := engine.GetMarket(mID)
		if !ok || (st.LongSizeUSD == 0 && st.ShortSizeUSD == 0) {
			continue
		}
		basePD, err := oracle_v2.GetPriceStrict(cfg.FeedID, perpMarkMaxAgeSec)
		if err != nil || basePD.Price == 0 {
			return types_v2.I128{}, false
		}
		markPrice := basePD.Price
		if cfg.IsRatio() {
			quotePD, qErr := oracle_v2.GetPriceStrict(cfg.QuoteFeedID, perpMarkMaxAgeSec)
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

func quoteTrancheBaseUSD8(isSenior bool, usdcUSD8 uint64, applyHaircutAndFee bool) (uint64, bool) {
	burnUPnL, okU := computeNetTraderUPnLUSD()
	if !okU {
		return 0, false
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
	if eqUSD == 0 || totSupply <= 0 {
		return 0, false
	}
	val, ok := fp.MulDivDown(eqUSD, 1_000_000, uint64(totSupply))
	if !ok || val == 0 {
		return 0, false
	}
	if applyHaircutAndFee {
		exitFeeBps := lp_vault.LPFeeBps()
		if exitFeeBps >= fp.BpsScale {
			return 0, false
		}
		val, ok = fp.MulDivDown(val, fp.BpsScale-exitFeeBps, fp.BpsScale)
		if !ok {
			return 0, false
		}
		val, ok = fp.MulDivDown(val, fp.BpsScale-haircutBps, fp.BpsScale)
		if !ok || val == 0 {
			return 0, false
		}
	}
	if usdcUSD8 > 0 && usdcUSD8 < fp.PriceScale {
		val, ok = fp.MulDivDown(val, usdcUSD8, fp.PriceScale)
		if !ok || val == 0 {
			return 0, false
		}
	}
	return val, true
}

// QuoteTrancheRawNavUSD8 returns raw gross NAV per share (1e8 USD, pre-exitFee/haircut) for buy/mint-side pricing.
func QuoteTrancheRawNavUSD8(isSenior bool, usdcUSD8 uint64) (uint64, bool) {
	return quoteTrancheBaseUSD8(isSenior, usdcUSD8, false)
}

// QuoteTrancheNavUSD8 returns live liquidation-adjusted NAV per share (1e8 USD per 1 sALP/ALP token).
func QuoteTrancheNavUSD8(isSenior bool, usdcUSD8 uint64) (uint64, bool) {
	return quoteTrancheBaseUSD8(isSenior, usdcUSD8, true)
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
	gp, ok := oracle_adapter.VerifyFreshSingleFeed(cross(cur), depegGuardFeedID, guardObs, 0)
	if !ok || gp == 0 {
		return 0, false
	}
	// Do NOT fail GetPriceUSD8 on USDC depeg (< minDepegGuard8): return discounted gp so liquidations
	// never freeze, while IsSafeMode blocks new borrows/leverage/withdrawCollateral.
	return gp, true
}

func (o *perpNavOracle) resolvePerpTrancheUSD8(cur realm, feedID, obs string) (uint64, bool) {
	if paused {
		return 0, false
	}
	gp, gOk := o.resolveGuardUSD8(cur, obs)
	if !gOk {
		return 0, false
	}
	isSenior := feedID == "SALP/USD"
	nav, ok := QuoteTrancheNavUSD8(isSenior, gp)
	if ok {
		return nav, true
	}
	// Under lp_vault stress (paused vault, unpaid claims queue, or zero residual equity),
	// keep Liquidate unblocked by flooring NAV at 1e-8 USD while IsSafeMode == true blocks borrows.
	var totSup int64
	if isSenior {
		totSup = lp_vault.SeniorTotalSupply()
	} else {
		totSup = lp_vault.TotalSupply()
	}
	if totSup > 0 && (lp_vault.IsPaused() || lp_vault.TotalUnpaidClaimsAusdc() > lp_vault.ClaimableAusdc()) {
		return 1, true
	}
	return 0, false
}

func (o *perpNavOracle) GetPriceUSD8(cur realm, collFeedID, loanFeedID, packedObs string) (uint64, uint64, bool) {
	if !isPerpFeed(collFeedID) && !isPerpFeed(loanFeedID) {
		return oracle_adapter.OracleHandle().GetPriceUSD8(cross(cur), collFeedID, loanFeedID, packedObs)
	}
	collObs, loanObs := splitObsPair(packedObs)

	var collUSD8, loanUSD8 uint64
	if isPerpFeed(collFeedID) {
		nav, ok := o.resolvePerpTrancheUSD8(cur, collFeedID, collObs)
		if !ok {
			return 0, 0, false
		}
		collUSD8 = nav
	} else {
		c, ok := oracle_adapter.VerifyFreshSingleFeed(cross(cur), collFeedID, collObs, 0)
		if !ok || c == 0 {
			return 0, 0, false
		}
		collUSD8 = c
	}

	if isPerpFeed(loanFeedID) {
		nav, ok := o.resolvePerpTrancheUSD8(cur, loanFeedID, loanObs)
		if !ok {
			return 0, 0, false
		}
		loanUSD8 = nav
	} else {
		l, ok := oracle_adapter.VerifyFreshSingleFeed(cross(cur), loanFeedID, loanObs, 0)
		if !ok || l == 0 {
			return 0, 0, false
		}
		loanUSD8 = l
	}

	return collUSD8, loanUSD8, true
}

func (o *perpNavOracle) GetPriceReadOnly(collFeedID, loanFeedID string) (uint64, uint64, bool) {
	base := oracle_adapter.OracleHandle()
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
	oracle_adapter.OracleHandle().AssertBridgeHealthy(reserveID)
}

func (o *perpNavOracle) IsSafeMode(feedID string) bool {
	if paused {
		return true
	}
	base := oracle_adapter.OracleHandle()
	if !isPerpFeed(feedID) {
		return base.IsSafeMode(feedID)
	}
	if lp_vault.IsPaused() || lp_vault.TotalUnpaidClaimsAusdc() > lp_vault.ClaimableAusdc() {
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
	if feedID == "SALP/USD" {
		return lp_vault.SeniorTotalSupply() <= 0
	}
	return lp_vault.TotalSupply() <= 0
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
