// Package pad implements the Astro Fun Launchpad Factory, Anti-Snipe Conviction
// Bonding Curve, Graduation Fee & Perp Insurance Seeding, and Creator / Treasury accounting.
package pad

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/ammmath"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/astroiface"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/conviction"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/arena"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/perp_gate"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/registry"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/vault"
)

const (
	DefaultTotalSupply    int64 = 1_000_000_000_000 // 1B tokens @ 3 decimals
	DefaultCurveTokens    int64 = 800_000_000_000   // 80% on bonding curve
	DefaultLPTokens       int64 = 200_000_000_000   // 20% reserved for DEX LP
	DefaultVirtualQuote   int64 = 15_000_000_000    // 15,000 virtual quote (6 decimals)
	DefaultVirtualTokens  int64 = 1_000_000_000_000
	MaxTeamLockPct        int64 = 20
)

type Launch struct {
	ID                string
	Name              string
	Symbol            string
	TokenKey          string
	QuoteKey          string
	Creator           address
	ProTier           bool
	ConvictionEnabled bool
	ArenaSeasonID     int64
	TeamLockPct       int64

	CreateHeight     int64
	TotalSupply      int64
	CurveRemaining   int64
	LPTokens         int64
	VirtualQuote     int64
	VirtualTokens    int64
	RaisedQuote      int64
	TargetRaiseQuote int64

	CreatorFeeAccrued int64
	HoldersCount      int64
	Graduated         bool
	LPLockID          string
	GradLPQuote       int64

	Balances avl.Tree // addr string -> int64 (unlocked liquid curve balance)
}

var (
	inited              bool
	selfAddr            address
	lockAdapter         astroiface.AstroLock
	quoteAssets         avl.Tree // quoteKey -> astroiface.QuoteAsset
	launches            avl.Tree // launchID -> *Launch
	treasuryAccrued     avl.Tree // quoteKey -> int64
	arenaEscrow         avl.Tree // quoteKey -> int64
	dexInitEscrow       avl.Tree // quoteKey -> int64
	perpInsuranceEscrow avl.Tree // quoteKey -> int64
	lpEscrow            avl.Tree // quoteKey -> int64
	launchSeq           int64
)

func Init(cur realm) {
	if inited {
		panic("pad: already initialized")
	}
	if !cur.Previous().IsUserCall() || !registry.IsAdmin(cur.Previous().Address()) {
		panic("pad: admin EOA only")
	}
	selfAddr = cur.Address()
	quoteAssets = avl.Tree{}
	launches = avl.Tree{}
	treasuryAccrued = avl.Tree{}
	arenaEscrow = avl.Tree{}
	dexInitEscrow = avl.Tree{}
	perpInsuranceEscrow = avl.Tree{}
	lpEscrow = avl.Tree{}
	launchSeq = 0
	inited = true
	chain.Emit("PadInit", "admin", cur.Previous().Address().String())
}

func requireInit() {
	if !inited {
		panic("pad: call Init first")
	}
}

func requireAdmin(cur realm) {
	requireInit()
	if !cur.Previous().IsUserCall() || !registry.IsAdmin(cur.Previous().Address()) {
		panic("pad: not admin")
	}
}

func requireAdminOrWiring(cur realm) {
	requireInit()
	if cur.Previous().IsUserCall() && registry.IsAdmin(cur.Previous().Address()) {
		return
	}
	wiringPkg := "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/adapters/onyx_wiring"
	wugnotPkg := "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/adapters/wugnot_adapter"
	if registry.Inited() {
		if p := registry.GetModule("wiring"); p != "" {
			wiringPkg = p
		}
		if p := registry.GetModule("wugnot_adapter"); p != "" {
			wugnotPkg = p
		}
	}
	if !cur.Previous().IsUserCall() && (cur.Previous().PkgPath() == wiringPkg || cur.Previous().PkgPath() == wugnotPkg) {
		return
	}
	panic("pad: not admin or wiring")
}

// RegisterQuoteAsset registers a canonical QuoteAsset adapter (aUSD / WUGNOT). Admin EOA or wiring realm.
func RegisterQuoteAsset(cur realm, asset astroiface.QuoteAsset) {
	requireAdminOrWiring(cur)
	if asset == nil || strings.TrimSpace(asset.Key()) == "" {
		panic("pad: invalid quote asset")
	}
	quoteAssets.Set(asset.Key(), asset)
	chain.Emit("PadRegisterQuoteAsset", "quoteKey", asset.Key())
}

// SetLockAdapter binds the canonical AstroLock adapter. Admin EOA or wiring realm.
func SetLockAdapter(cur realm, lock astroiface.AstroLock) {
	requireAdminOrWiring(cur)
	if lock == nil {
		panic("pad: nil lock adapter")
	}
	lockAdapter = lock
	chain.Emit("PadLockAdapterSet", "admin", cur.Previous().Address().String())
}

func getQuoteAsset(quoteKey string) astroiface.QuoteAsset {
	v, ok := quoteAssets.Get(quoteKey)
	if !ok || v == nil {
		panic("pad: unsupported quoteAsset " + quoteKey)
	}
	return v.(astroiface.QuoteAsset)
}

func addEscrow(tree *avl.Tree, key string, delta int64) {
	if delta == 0 {
		return
	}
	var cur int64
	if v, ok := tree.Get(key); ok {
		cur, _ = v.(int64)
	}
	tree.Set(key, cur+delta)
}

func getEscrow(tree *avl.Tree, key string) int64 {
	v, ok := tree.Get(key)
	if !ok {
		return 0
	}
	n, _ := v.(int64)
	return n
}

func getLaunch(id string) *Launch {
	v, ok := launches.Get(id)
	if !ok {
		panic("pad: unknown launch " + id)
	}
	return v.(*Launch)
}

func getBal(l *Launch, who address) int64 {
	v, ok := l.Balances.Get(who.String())
	if !ok {
		return 0
	}
	n, _ := v.(int64)
	return n
}

func setBal(l *Launch, who address, bal int64) {
	prev := getBal(l, who)
	if prev == 0 && bal > 0 {
		l.HoldersCount++
	} else if prev > 0 && bal == 0 && l.HoldersCount > 0 {
		l.HoldersCount--
	}
	l.Balances.Set(who.String(), bal)
}

// CreateLaunch creates a new fair bonding-curve launch, collecting Creation Fee (70% Treasury / 30% Arena).
func CreateLaunch(
	cur realm,
	name, symbol, quoteKey string,
	proTier, convictionEnabled, enrollArena bool,
	teamLockPct int64,
) string {
	requireInit()
	if !cur.Previous().IsUserCall() {
		panic("pad: EOA caller only")
	}
	if registry.IsPaused("create") {
		panic("pad: launch creation paused")
	}
	name = strings.TrimSpace(name)
	symbol = strings.ToUpper(strings.TrimSpace(symbol))
	quoteKey = strings.TrimSpace(quoteKey)
	if len(name) < 2 || len(name) > 32 || len(symbol) < 2 || len(symbol) > 10 {
		panic("pad: invalid token name or symbol")
	}
	if teamLockPct < 0 || teamLockPct > MaxTeamLockPct {
		panic("pad: teamLockPct exceeds 20% hard cap")
	}

	asset := getQuoteAsset(quoteKey)
	creator := cur.Previous().Address()
	creationFee := registry.CurrentCreationFee()
	if creationFee > 0 {
		if err := asset.TransferFrom(creator, selfAddr, creationFee, cur); err != nil {
			panic("pad: creation fee transfer failed: " + err.Error())
		}
	}

	launchSeq++
	id := strings.ToLower(symbol) + "_" + strconv.FormatInt(launchSeq, 10)
	var seasonID int64
	if arena.ActiveSeasonID() > 0 {
		activeSid := arena.ActiveSeasonID()
		treBps, _ := registry.CreationSplitBps()
		toTre := ammmath.MulDiv(creationFee, treBps, astroiface.BPS)
		toArena := creationFee - toTre
		addEscrow(&treasuryAccrued, quoteKey, toTre)
		addEscrow(&arenaEscrow, quoteKey, toArena)
		if toArena > 0 {
			arena.FundBoostPool(cross(cur), activeSid, toArena)
		}
		if enrollArena && !registry.IsPaused("arena_enroll") {
			arena.EnrollLaunch(cross(cur), activeSid, id)
			seasonID = activeSid
		}
	} else {
		addEscrow(&treasuryAccrued, quoteKey, creationFee)
	}

	l := &Launch{
		ID:                id,
		Name:              name,
		Symbol:            symbol,
		TokenKey:          "astrofun:" + id,
		QuoteKey:          quoteKey,
		Creator:           creator,
		ProTier:           proTier,
		ConvictionEnabled: convictionEnabled,
		ArenaSeasonID:     seasonID,
		TeamLockPct:       teamLockPct,
		CreateHeight:      runtime.ChainHeight(),
		TotalSupply:       DefaultTotalSupply,
		CurveRemaining:    DefaultCurveTokens,
		LPTokens:          DefaultLPTokens,
		VirtualQuote:      DefaultVirtualQuote,
		VirtualTokens:     DefaultVirtualTokens,
		TargetRaiseQuote:  registry.GradTierTarget(proTier),
		Balances:          avl.Tree{},
	}
	launches.Set(id, l)
	chain.Emit("LaunchCreated", "launchID", id, "creator", creator.String(), "quoteKey", quoteKey, "creationFee", strconv.FormatInt(creationFee, 10))
	return id
}

func feeParamsForLaunch(l *Launch) conviction.FeeParams {
	fp := conviction.DefaultFeeParams()
	if !l.ConvictionEnabled {
		fp.MaxFeeBps = fp.BaseFeeBps
		fp.DecayBlocks = 0
	}
	return fp
}

func routeCurveFees(cur realm, l *Launch, split conviction.FeeSplit) {
	asset := getQuoteAsset(l.QuoteKey)
	if split.YieldVault > 0 {
		if err := asset.Transfer(vault.Address(), split.YieldVault, cur); err != nil {
			panic("pad: vault transfer failed: " + err.Error())
		}
		vault.DepositYield(cross(cur), l.ID, l.QuoteKey, split.YieldVault)
	}
	if split.Creator > 0 {
		l.CreatorFeeAccrued += split.Creator
	}
	if split.Arena > 0 && l.ArenaSeasonID > 0 {
		addEscrow(&arenaEscrow, l.QuoteKey, split.Arena)
		arena.FundBoostPool(cross(cur), l.ArenaSeasonID, split.Arena)
	}
	if split.Protocol > 0 {
		addEscrow(&treasuryAccrued, l.QuoteKey, split.Protocol)
	}
}

// BuyAndLock buys tokens from the Conviction Bonding Curve and optionally locks 7d/30d/90d in AstroLock + Vault.
func BuyAndLock(
	cur realm,
	launchID string,
	grossQuote int64,
	tier conviction.Tier,
	minTokensOut int64,
) (tokensOut int64, lockID string) {
	requireInit()
	if !cur.Previous().IsUserCall() {
		panic("pad: EOA caller only")
	}
	if registry.IsPaused("buy") {
		panic("pad: buying paused")
	}
	if grossQuote <= 0 {
		panic("pad: grossQuote must be positive")
	}
	l := getLaunch(launchID)
	if l.Graduated || l.CurveRemaining <= 0 {
		panic("pad: launch already graduated or curve exhausted")
	}

	buyer := cur.Previous().Address()
	asset := getQuoteAsset(l.QuoteKey)
	elapsed := runtime.ChainHeight() - l.CreateHeight
	if elapsed < 0 {
		elapsed = 0
	}
	fp := feeParamsForLaunch(l)
	inArena := l.ArenaSeasonID > 0

	effBps := conviction.EffectiveFeeBps(elapsed, tier, fp)
	split := conviction.SplitTradeFee(grossQuote, elapsed, tier, inArena, fp)

	// Cap buy at remaining curve supply cleanly and avoid charging buyer for unused quote.
	maxNet := ammmath.MaxNetInForTokenOut(l.VirtualQuote, l.VirtualTokens, l.CurveRemaining)
	usedGross := grossQuote
	if split.Net > maxNet && maxNet > 0 {
		usedGross = ammmath.MulDivCeil(maxNet, astroiface.BPS, astroiface.BPS-effBps)
		if usedGross > grossQuote {
			usedGross = grossQuote
		}
		split = conviction.SplitTradeFee(usedGross, elapsed, tier, inArena, fp)
		if split.Net > maxNet {
			usedGross--
			split = conviction.SplitTradeFee(usedGross, elapsed, tier, inArena, fp)
		}
	}
	if split.Net <= 0 {
		panic("pad: net buy amount too small")
	}

	if err := asset.TransferFrom(buyer, selfAddr, usedGross, cur); err != nil {
		panic("pad: quote transferFrom failed: " + err.Error())
	}

	tokensOut, newVU, newVT := ammmath.BuyTokens(l.VirtualQuote, l.VirtualTokens, split.Net)
	if tokensOut < minTokensOut {
		panic("pad: slippage exceeded minTokensOut")
	}
	if tokensOut > l.CurveRemaining {
		panic("pad: curve supply invariant violated")
	}

	l.VirtualQuote = newVU
	l.VirtualTokens = newVT
	l.CurveRemaining -= tokensOut
	l.RaisedQuote += split.Net

	routeCurveFees(cur, l, split)

	var lockedDelta int64
	if tier == conviction.TierLiquid {
		setBal(l, buyer, getBal(l, buyer)+tokensOut)
	} else {
		if lockAdapter == nil {
			panic("pad: AstroLock adapter required for locked buys")
		}
		unlockH := runtime.ChainHeight() + conviction.TierLockBlocks(tier)
		var err error
		lockID, err = lockAdapter.CreateTimeLock(l.TokenKey, buyer, tokensOut, unlockH, "BELIEVER_LOCK", cur)
		if err != nil {
			panic("pad: AstroLock failed: " + err.Error())
		}
		vault.RegisterLockPosition(cross(cur), l.ID, lockID, l.QuoteKey, buyer, tokensOut, tier, unlockH)
		lockedDelta = tokensOut
		l.HoldersCount++
	}

	if inArena {
		arena.RecordTrade(cross(cur), l.ArenaSeasonID, l.ID, buyer, true, split.Net, tokensOut, lockedDelta, split.TotalFee)
	}
	chain.Emit("CurveBuy", "launchID", l.ID, "buyer", buyer.String(), "gross", strconv.FormatInt(usedGross, 10), "tokens", strconv.FormatInt(tokensOut, 10))
	return tokensOut, lockID
}

// Sell sells unlocked bonding curve tokens back into the curve. NEVER paused (always-exit invariant).
func Sell(cur realm, launchID string, tokensIn, minQuoteOut int64) int64 {
	requireInit()
	if !cur.Previous().IsUserCall() {
		panic("pad: EOA caller only")
	}
	if tokensIn <= 0 {
		panic("pad: tokensIn must be positive")
	}
	l := getLaunch(launchID)
	if l.Graduated {
		panic("pad: graduated token trades on DEX")
	}
	seller := cur.Previous().Address()
	curBal := getBal(l, seller)
	if curBal < tokensIn {
		panic("pad: insufficient unlocked token balance")
	}

	grossOut, newVU, newVT := ammmath.SellTokens(l.VirtualQuote, l.VirtualTokens, tokensIn)
	if grossOut > l.RaisedQuote {
		panic("pad: sell exceeds raised quote reserve")
	}

	elapsed := runtime.ChainHeight() - l.CreateHeight
	if elapsed < 0 {
		elapsed = 0
	}
	fp := feeParamsForLaunch(l)
	split := conviction.SplitTradeFee(grossOut, elapsed, conviction.TierLiquid, l.ArenaSeasonID > 0, fp)
	if split.Net < minQuoteOut {
		panic("pad: slippage exceeded minQuoteOut")
	}

	// CEI: update seller balance & curve reserves before external fee routing and payout.
	setBal(l, seller, curBal-tokensIn)
	l.VirtualQuote = newVU
	l.VirtualTokens = newVT
	l.CurveRemaining += tokensIn
	l.RaisedQuote -= grossOut

	routeCurveFees(cur, l, split)

	asset := getQuoteAsset(l.QuoteKey)
	if err := asset.Transfer(seller, split.Net, cur); err != nil {
		panic("pad: seller payout failed: " + err.Error())
	}
	if l.ArenaSeasonID > 0 {
		arena.RecordTrade(cross(cur), l.ArenaSeasonID, l.ID, seller, false, grossOut, 0, 0, split.TotalFee)
	}
	chain.Emit("CurveSell", "launchID", l.ID, "seller", seller.String(), "tokens", strconv.FormatInt(tokensIn, 10), "netOut", strconv.FormatInt(split.Net, 10))
	return split.Net
}

// Graduate transitions a curve reaching TargetRaiseQuote (or sellout) to DEX LP + Perp Insurance seed. Permissionless.
func Graduate(cur realm, launchID string) (lpQuote, gradFee int64) {
	requireInit()
	l := getLaunch(launchID)
	if l.Graduated {
		panic("pad: already graduated")
	}
	if !ammmath.CanGraduate(l.RaisedQuote, l.TargetRaiseQuote) && l.CurveRemaining > 0 {
		panic("pad: graduation threshold not met")
	}
	if lockAdapter == nil {
		panic("pad: AstroLock adapter required for LP lock")
	}

	gradFee = ammmath.MulDiv(l.RaisedQuote, registry.GradFeeBps(), astroiface.BPS)
	keeperBps, insBps, _ := registry.GradSplitBps()
	toKeeper := ammmath.MulDiv(gradFee, keeperBps, astroiface.BPS)
	toIns := ammmath.MulDiv(gradFee, insBps, astroiface.BPS)
	toTre := gradFee - toKeeper - toIns

	var boost int64
	if arena.ActiveSeasonID() > 0 || arena.ReservedBoost(l.ID) > 0 {
		boost = arena.ConsumeLPBoost(cross(cur), l.ID)
	}
	if boost > 0 {
		curArena := getEscrow(&arenaEscrow, l.QuoteKey)
		if boost > curArena {
			boost = curArena
		}
		arenaEscrow.Set(l.QuoteKey, curArena-boost)
	}

	lpQuote = l.RaisedQuote - gradFee + boost
	l.Graduated = true
	l.GradLPQuote = lpQuote

	addEscrow(&dexInitEscrow, l.QuoteKey, toKeeper)
	addEscrow(&perpInsuranceEscrow, l.QuoteKey, toIns)
	addEscrow(&treasuryAccrued, l.QuoteKey, toTre)
	addEscrow(&lpEscrow, l.QuoteKey, lpQuote)

	// Lock LP tokens permanently (10 years @ 2s blocks) via AstroLock.
	lpLockID, err := lockAdapter.CreateTimeLock(l.TokenKey+":LP", selfAddr, l.LPTokens, runtime.ChainHeight()+157_680_000, "LP_LOCK", cur)
	if err != nil {
		panic("pad: LP AstroLock failed: " + err.Error())
	}
	l.LPLockID = lpLockID

	circTokens := l.TotalSupply - l.CurveRemaining
	perp_gate.RegisterGraduatedToken(cross(cur), l.ID, l.TokenKey, l.QuoteKey, circTokens, true, toIns)

	chain.Emit("LaunchGraduated", "launchID", l.ID, "lpQuote", strconv.FormatInt(lpQuote, 10), "gradFee", strconv.FormatInt(gradFee, 10), "insSeed", strconv.FormatInt(toIns, 10))
	return lpQuote, gradFee
}

// ClaimCreatorFee lets the creator withdraw accrued fees once HoldersCount >= MinCreatorClaimHolders or Graduated. NEVER paused.
func ClaimCreatorFee(cur realm, launchID string) int64 {
	requireInit()
	if !cur.Previous().IsUserCall() {
		panic("pad: EOA caller only")
	}
	l := getLaunch(launchID)
	if cur.Previous().Address() != l.Creator {
		panic("pad: creator only")
	}
	if !l.Graduated && l.HoldersCount < registry.MinCreatorClaimHolders() {
		panic("pad: creator claim requires graduated or min holder count")
	}
	amt := l.CreatorFeeAccrued
	if amt <= 0 {
		panic("pad: no creator fees accrued")
	}
	l.CreatorFeeAccrued = 0
	asset := getQuoteAsset(l.QuoteKey)
	if err := asset.Transfer(l.Creator, amt, cur); err != nil {
		panic("pad: creator fee transfer failed: " + err.Error())
	}
	chain.Emit("CreatorFeeClaimed", "launchID", l.ID, "creator", l.Creator.String(), "amount", strconv.FormatInt(amt, 10))
	return amt
}

// WithdrawTreasury transfers accrued protocol treasury revenue to registry.Treasury(). NEVER paused.
func WithdrawTreasury(cur realm, quoteKey string) int64 {
	requireAdmin(cur)
	amt := getEscrow(&treasuryAccrued, quoteKey)
	if amt <= 0 {
		panic("pad: no treasury balance for " + quoteKey)
	}
	treasuryAccrued.Set(quoteKey, int64(0))
	asset := getQuoteAsset(quoteKey)
	to := registry.Treasury()
	if err := asset.Transfer(to, amt, cur); err != nil {
		panic("pad: treasury transfer failed: " + err.Error())
	}
	chain.Emit("TreasuryWithdrawn", "quoteKey", quoteKey, "to", to.String(), "amount", strconv.FormatInt(amt, 10))
	return amt
}

func Inited() bool {
	return inited
}

// Address returns pad realm's on-chain address (used by EOA ApproveAUSD / Approve).
func Address() address {
	requireInit()
	return selfAddr
}

func BalanceOf(launchID string, owner address) int64 {
	requireInit()
	return getBal(getLaunch(launchID), owner)
}

func LaunchStats(launchID string) (raised, target, creatorFee, holders int64, graduated bool, lpQuote int64) {
	requireInit()
	l := getLaunch(launchID)
	return l.RaisedQuote, l.TargetRaiseQuote, l.CreatorFeeAccrued, l.HoldersCount, l.Graduated, l.GradLPQuote
}

func TreasuryBalance(quoteKey string) int64 {
	return getEscrow(&treasuryAccrued, quoteKey)
}

func PerpInsuranceBalance(quoteKey string) int64 {
	return getEscrow(&perpInsuranceEscrow, quoteKey)
}

func Render(path string) string {
	_ = path
	if !inited {
		return "# Astro Fun Launchpad\n\n> Not initialized.\n"
	}
	out := "# Astro Fun Launchpad (`onyx-1` target)\n\n"
	out += "- Launches: `" + strconv.Itoa(launches.Size()) + "`\n\n"
	launches.Iterate("", "", func(key string, value any) bool {
		l := value.(*Launch)
		out += "- **" + l.Name + " ($" + l.Symbol + ")** (`" + key + "` / " + l.QuoteKey + "): raised=`" +
			strconv.FormatInt(l.RaisedQuote, 10) + "`/`" + strconv.FormatInt(l.TargetRaiseQuote, 10) +
			"` graduated=`" + strconv.FormatBool(l.Graduated) + "`\n"
		return false
	})
	return out
}

func resetForTest() {
	inited = false
	selfAddr = ""
	lockAdapter = nil
	quoteAssets = avl.Tree{}
	launches = avl.Tree{}
	treasuryAccrued = avl.Tree{}
	arenaEscrow = avl.Tree{}
	dexInitEscrow = avl.Tree{}
	perpInsuranceEscrow = avl.Tree{}
	lpEscrow = avl.Tree{}
	launchSeq = 0
}
