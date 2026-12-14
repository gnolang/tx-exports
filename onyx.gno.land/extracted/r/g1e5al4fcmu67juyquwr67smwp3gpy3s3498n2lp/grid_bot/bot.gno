// Package grid_bot implements Anthesis Phase 2 autonomous on-chain grid
// trading for copy-trading vaults without changing Vault custody, shares, fees,
// or drawdown guardrails.
package grid_bot

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/vaultmath"
	"gno.land/p/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/venue"
	"gno.land/r/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/gnoswap_adapter"
	"gno.land/r/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/vaults"
)

// vaultBridge abstracts cross-realm calls into vaults so local unit tests can
// swap in deterministic mocks while production calls vaults directly.
type vaultBridge interface {
	GetVaultJSON(vaultID uint64) string
	ExecuteTrade(cur realm, vaultID uint64, zeroForOne bool, amountIn int64) int64
}

type liveVaultBridge struct{}

func (liveVaultBridge) GetVaultJSON(vaultID uint64) string {
	return vaults.GetVaultJSON(vaultID)
}

func (liveVaultBridge) ExecuteTrade(cur realm, vaultID uint64, zeroForOne bool, amountIn int64) int64 {
	return vaults.ExecuteTrade(cross(cur), vaultID, zeroForOne, amountIn)
}

var (
	admin       address
	botAddr     address
	botPkgPath  string
	priceVenue  venue.Venue
	activeVault vaultBridge

	gridsTree = avl.NewTree() // padded vaultID -> *GridStrategy
)

func init(cur realm) {
	admin = cur.Previous().Address()
	botAddr = cur.Address()
	botPkgPath = cur.PkgPath()
	priceVenue = gnoswap_adapter.NewVenue()
	activeVault = liveVaultBridge{}
}

// GetBotAddress returns the package address leaders pass to vaults.SetOperator.
func GetBotAddress() address {
	return botAddr
}

// GetBotPkgPath returns the canonical package path for SetOperator BOT registration.
func GetBotPkgPath() string {
	return botPkgPath
}

// ConfigureGrid creates or updates an autonomous grid trading configuration for
// vaultID. Restricted strictly to the vault's on-chain Leader.
func ConfigureGrid(
	cur realm,
	vaultID uint64,
	lowerPriceE6 int64,
	upperPriceE6 int64,
	numGrids int64,
	orderSizeBase int64,
	cooldownBlocks int64,
) {
	if vaultID == 0 {
		panic("grid_bot: invalid vault ID")
	}
	if lowerPriceE6 <= 0 || upperPriceE6 <= lowerPriceE6 {
		panic("grid_bot: upperPriceE6 must exceed lowerPriceE6 > 0")
	}
	if numGrids < MinGridLevels || numGrids > MaxGridLevels {
		panic(ufmt.Sprintf("grid_bot: numGrids %d outside [%d, %d]", numGrids, MinGridLevels, MaxGridLevels))
	}
	if orderSizeBase < MinOrderBase {
		panic(ufmt.Sprintf("grid_bot: orderSizeBase %d below minimum %d", orderSizeBase, MinOrderBase))
	}
	if cooldownBlocks < 0 || cooldownBlocks > MaxCooldownBlocks {
		panic(ufmt.Sprintf("grid_bot: cooldownBlocks %d outside [0, %d]", cooldownBlocks, MaxCooldownBlocks))
	}
	if (upperPriceE6-lowerPriceE6)/numGrids <= 0 {
		panic("grid_bot: grid step price must be positive")
	}

	snap := mustGetVaultSnapshot(vaultID)
	caller := cur.Previous().Address()
	if caller != snap.Leader {
		panic("grid_bot: vault leader only")
	}

	spot := querySpotPriceE6(snap.QuoteToken, snap.BaseToken)
	buyLvl, sellLvl, anchorLvl := initialGridBracket(spot, lowerPriceE6, upperPriceE6, numGrids)

	key := padKey(vaultID)
	existing := getGrid(vaultID)
	fills := make([]*GridFill, 0)
	var totalFills uint64
	if existing != nil {
		fills = existing.Fills
		totalFills = existing.TotalFills
	}

	g := &GridStrategy{
		VaultID:          vaultID,
		Leader:           snap.Leader,
		BaseToken:        snap.BaseToken,
		QuoteToken:       snap.QuoteToken,
		LowerPriceE6:     lowerPriceE6,
		UpperPriceE6:     upperPriceE6,
		NumGrids:         numGrids,
		OrderSizeBase:    orderSizeBase,
		CooldownBlocks:   cooldownBlocks,
		Active:           true,
		NextBuyLevel:     buyLvl,
		NextSellLevel:    sellLvl,
		LastFilledLevel:  anchorLvl,
		LastTriggerBlock: 0,
		LastSpotPriceE6:  spot,
		TotalFills:       totalFills,
		Fills:            fills,
	}
	gridsTree.Set(key, g)

	chain.Emit(
		"GridConfigured",
		"vaultID", strconv.FormatUint(vaultID, 10),
		"leader", snap.Leader.String(),
		"lowerPriceE6", strconv.FormatInt(lowerPriceE6, 10),
		"upperPriceE6", strconv.FormatInt(upperPriceE6, 10),
		"numGrids", strconv.FormatInt(numGrids, 10),
		"orderSizeBase", strconv.FormatInt(orderSizeBase, 10),
	)
}

// SetGridActive pauses or resumes the automated grid strategy for vaultID.
func SetGridActive(cur realm, vaultID uint64, active bool) {
	g := mustGetGrid(vaultID)
	snap := mustGetVaultSnapshot(vaultID)
	if cur.Previous().Address() != snap.Leader {
		panic("grid_bot: vault leader only")
	}
	g.Active = active
	chain.Emit(
		"GridActiveUpdated",
		"vaultID", strconv.FormatUint(vaultID, 10),
		"active", strconv.FormatBool(active),
	)
}

// Step is a permissionless grid crank (callable by the Safety Keeper Bot or
// any user). It checks live GnoSwap spot pricing against the configured grid
// bounds and executes one bounded rebalance through vaults.ExecuteTrade.
func Step(cur realm, vaultID uint64) (int64, int64) {
	g := mustGetGrid(vaultID)
	snap := mustGetVaultSnapshot(vaultID)
	plan := evaluateStep(g, snap, runtime.ChainHeight())
	if !plan.ShouldStep {
		panic("grid_bot: " + plan.Reason)
	}

	amountOut := activeVault.ExecuteTrade(cross(cur), vaultID, plan.ZeroForOne, plan.AmountIn)
	now := time.Now().Unix()
	height := runtime.ChainHeight()

	g.TotalFills++
	g.LastFilledLevel = plan.TargetLevel
	g.LastTriggerBlock = height
	g.LastSpotPriceE6 = plan.SpotPriceE6

	if plan.TargetLevel > 0 {
		g.NextBuyLevel = plan.TargetLevel - 1
	} else {
		g.NextBuyLevel = -1
	}
	if plan.TargetLevel < g.NumGrids {
		g.NextSellLevel = plan.TargetLevel + 1
	} else {
		g.NextSellLevel = -1
	}

	fill := &GridFill{
		ID:          g.TotalFills,
		BlockHeight: height,
		Timestamp:   now,
		Caller:      cur.Previous().Address(),
		ZeroForOne:  plan.ZeroForOne,
		GridLevel:   plan.TargetLevel,
		SpotPriceE6: plan.SpotPriceE6,
		AmountIn:    plan.AmountIn,
		AmountOut:   amountOut,
	}
	appendGridFill(g, fill)

	chain.Emit(
		"GridStepExecuted",
		"vaultID", strconv.FormatUint(vaultID, 10),
		"fillID", strconv.FormatUint(fill.ID, 10),
		"zeroForOne", strconv.FormatBool(plan.ZeroForOne),
		"gridLevel", strconv.FormatInt(plan.TargetLevel, 10),
		"spotPriceE6", strconv.FormatInt(plan.SpotPriceE6, 10),
		"amountIn", strconv.FormatInt(plan.AmountIn, 10),
		"amountOut", strconv.FormatInt(amountOut, 10),
	)
	return plan.AmountIn, amountOut
}

// GetGridJSON returns full live telemetry for vaultID's grid strategy and
// whether a rebalance step is currently triggered.
func GetGridJSON(vaultID uint64) string {
	g := getGrid(vaultID)
	if g == nil {
		return ufmt.Sprintf(`{"vaultId":%d,"configured":false}`, vaultID)
	}
	snap, snapErr := tryGetVaultSnapshot(vaultID)
	if snapErr != nil {
		return ufmt.Sprintf(`{"vaultId":%d,"configured":true,"error":%s}`, vaultID, jsonStr(snapErr.Error()))
	}
	plan := evaluateStep(g, snap, runtime.ChainHeight())
	return formatGridJSON(g, snap, plan, true)
}

// GetGridsJSON returns a JSON array summarizing all configured grid strategies.
func GetGridsJSON() string {
	var b strings.Builder
	b.WriteString("[")
	first := true
	height := runtime.ChainHeight()
	gridsTree.Iterate("", "", func(_ string, val any) bool {
		g := val.(*GridStrategy)
		snap, err := tryGetVaultSnapshot(g.VaultID)
		if err != nil {
			return false
		}
		plan := evaluateStep(g, snap, height)
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(formatGridJSON(g, snap, plan, false))
		return false
	})
	b.WriteString("]")
	return b.String()
}

// ---------- Core Grid Evaluation & Price Helpers ----------

func evaluateStep(g *GridStrategy, snap *VaultSnapshot, blockHeight int64) StepPlan {
	spot := querySpotPriceE6(snap.QuoteToken, snap.BaseToken)
	plan := StepPlan{
		SpotPriceE6: spot,
	}

	if !g.Active {
		plan.Reason = "grid strategy is paused"
		return plan
	}
	if snap.Status != "ACTIVE" {
		plan.Reason = "vault is " + snap.Status
		return plan
	}
	if snap.Operator != botAddr || snap.OperatorKind != venue.OperatorKindBot {
		plan.Reason = "vault operator is not delegated to grid_bot"
		return plan
	}
	if g.LastTriggerBlock > 0 && blockHeight-g.LastTriggerBlock < g.CooldownBlocks {
		plan.Reason = "cooldown active"
		return plan
	}

	// Priority check: Buy dip when spot <= NextBuyLevel price.
	if g.NextBuyLevel >= 0 {
		buyTrigger := priceAtLevel(g.LowerPriceE6, g.UpperPriceE6, g.NumGrids, g.NextBuyLevel)
		if spot <= buyTrigger {
			target := deepestCrossedBuyLevel(spot, g.LowerPriceE6, g.UpperPriceE6, g.NumGrids, g.NextBuyLevel)
			amtIn := cappedBuyAmountIn(g.OrderSizeBase, snap)
			if amtIn <= 0 {
				plan.Reason = "insufficient wugnot balance for buy rung"
				return plan
			}
			plan.ShouldStep = true
			plan.ZeroForOne = true
			plan.TargetLevel = target
			plan.TriggerPrice = buyTrigger
			plan.AmountIn = amtIn
			plan.Reason = "READY_BUY"
			return plan
		}
	}

	// Check Sell rally when spot >= NextSellLevel price.
	if g.NextSellLevel >= 0 {
		sellTrigger := priceAtLevel(g.LowerPriceE6, g.UpperPriceE6, g.NumGrids, g.NextSellLevel)
		if spot >= sellTrigger {
			target := highestCrossedSellLevel(spot, g.LowerPriceE6, g.UpperPriceE6, g.NumGrids, g.NextSellLevel)
			amtIn := cappedSellAmountIn(g.OrderSizeBase, spot, snap)
			if amtIn <= 0 {
				plan.Reason = "insufficient GNS balance for sell rung"
				return plan
			}
			plan.ShouldStep = true
			plan.ZeroForOne = false
			plan.TargetLevel = target
			plan.TriggerPrice = sellTrigger
			plan.AmountIn = amtIn
			plan.Reason = "READY_SELL"
			return plan
		}
	}

	plan.Reason = "spot inside active grid band"
	return plan
}

// PriceAtLevel computes the price threshold (e6) at integer grid line lvl in [0..numGrids].
func PriceAtLevel(lowerE6, upperE6, numGrids, lvl int64) int64 {
	return priceAtLevel(lowerE6, upperE6, numGrids, lvl)
}

func priceAtLevel(lowerE6, upperE6, numGrids, lvl int64) int64 {
	if lvl <= 0 {
		return lowerE6
	}
	if lvl >= numGrids {
		return upperE6
	}
	return lowerE6 + vaultmath.MulDivDown(upperE6-lowerE6, lvl, numGrids)
}

// initialGridBracket places NextBuyLevel below spot and NextSellLevel above spot
// with a boundary buffer so initial configuration never triggers churn at current price.
func initialGridBracket(spot, lowerE6, upperE6, numGrids int64) (nextBuy, nextSell, anchor int64) {
	if spot <= lowerE6 {
		return -1, 1, 0
	}
	if spot >= upperE6 {
		return numGrids - 1, -1, numGrids
	}

	step := (upperE6 - lowerE6) / numGrids
	margin := (step * InitBoundaryMarginPct) / 100
	if margin <= 0 {
		margin = 1
	}

	floorLvl := vaultmath.MulDivDown(spot-lowerE6, numGrids, upperE6-lowerE6)
	floorPrice := priceAtLevel(lowerE6, upperE6, numGrids, floorLvl)
	ceilLvl := floorLvl + 1
	ceilPrice := priceAtLevel(lowerE6, upperE6, numGrids, ceilLvl)

	if spot-floorPrice <= margin {
		anchor = floorLvl
		if floorLvl > 0 {
			nextBuy = floorLvl - 1
		} else {
			nextBuy = -1
		}
		nextSell = floorLvl + 1
		return nextBuy, nextSell, anchor
	}

	if ceilPrice-spot <= margin && ceilLvl <= numGrids {
		anchor = ceilLvl
		nextBuy = ceilLvl - 1
		if ceilLvl < numGrids {
			nextSell = ceilLvl + 1
		} else {
			nextSell = -1
		}
		return nextBuy, nextSell, anchor
	}

	return floorLvl, ceilLvl, floorLvl
}

func deepestCrossedBuyLevel(spot, lowerE6, upperE6, numGrids, maxLevel int64) int64 {
	best := maxLevel
	for lvl := maxLevel - 1; lvl >= 0; lvl-- {
		if spot <= priceAtLevel(lowerE6, upperE6, numGrids, lvl) {
			best = lvl
		} else {
			break
		}
	}
	return best
}

func highestCrossedSellLevel(spot, lowerE6, upperE6, numGrids, minLevel int64) int64 {
	best := minLevel
	for lvl := minLevel + 1; lvl <= numGrids; lvl++ {
		if spot >= priceAtLevel(lowerE6, upperE6, numGrids, lvl) {
			best = lvl
		} else {
			break
		}
	}
	return best
}

func cappedBuyAmountIn(desiredBase int64, snap *VaultSnapshot) int64 {
	// Keep slight 5% headroom below MaxTradeBps so tiny price ticks don't revert vaults.
	maxByRisk := vaultmath.MulDivDown(snap.TotalNav, snap.MaxTradeBps, vaultmath.BPSDenominator)
	safeRiskCap := vaultmath.MulDivDown(maxByRisk, 95, 100)

	amt := desiredBase
	if amt > snap.WugnotBalance {
		amt = snap.WugnotBalance
	}
	if safeRiskCap > 0 && amt > safeRiskCap {
		amt = safeRiskCap
	}
	if amt < 10_000 {
		return 0
	}
	return amt
}

func cappedSellAmountIn(desiredBase, spotE6 int64, snap *VaultSnapshot) int64 {
	if spotE6 <= 0 || snap.GnsBalance <= 0 {
		return 0
	}
	maxBaseRisk := vaultmath.MulDivDown(snap.TotalNav, snap.MaxTradeBps, vaultmath.BPSDenominator)
	safeBaseCap := vaultmath.MulDivDown(maxBaseRisk, 95, 100)

	sellBaseTarget := desiredBase
	if safeBaseCap > 0 && sellBaseTarget > safeBaseCap {
		sellBaseTarget = safeBaseCap
	}

	gnsAmt := vaultmath.MulDivDown(sellBaseTarget, PriceScale, spotE6)
	if gnsAmt > snap.GnsBalance {
		gnsAmt = snap.GnsBalance
	}
	// Ensure trade value in base terms exceeds dust floor (10_000 ugnot).
	if vaultmath.MulDivDown(gnsAmt, spotE6, PriceScale) < 10_000 {
		return 0
	}
	return gnsAmt
}

func querySpotPriceE6(quoteToken, baseToken string) int64 {
	if priceVenue == nil {
		panic("grid_bot: price venue not configured")
	}
	out, err := priceVenue.Quote(quoteToken, baseToken, PriceScale)
	if err != nil || out <= 0 {
		panic("grid_bot: spot quote failed")
	}
	return out
}

func mustGetVaultSnapshot(vaultID uint64) *VaultSnapshot {
	snap, err := tryGetVaultSnapshot(vaultID)
	if err != nil {
		panic(err.Error())
	}
	return snap
}

func tryGetVaultSnapshot(vaultID uint64) (*VaultSnapshot, error) {
	raw := activeVault.GetVaultJSON(vaultID)
	return parseVaultSnapshot(raw)
}

func getGrid(vaultID uint64) *GridStrategy {
	val := gridsTree.Get(padKey(vaultID))
	if val == nil {
		return nil
	}
	return val.(*GridStrategy)
}

func mustGetGrid(vaultID uint64) *GridStrategy {
	g := getGrid(vaultID)
	if g == nil {
		panic(ufmt.Sprintf("grid_bot: vault %d has no configured grid", vaultID))
	}
	return g
}

func appendGridFill(g *GridStrategy, f *GridFill) {
	if len(g.Fills) >= MaxGridFillsLog {
		copy(g.Fills, g.Fills[1:])
		g.Fills[len(g.Fills)-1] = f
		return
	}
	g.Fills = append(g.Fills, f)
}

func formatGridJSON(g *GridStrategy, snap *VaultSnapshot, plan StepPlan, includeFills bool) string {
	nextBuyPrice := int64(0)
	if g.NextBuyLevel >= 0 {
		nextBuyPrice = priceAtLevel(g.LowerPriceE6, g.UpperPriceE6, g.NumGrids, g.NextBuyLevel)
	}
	nextSellPrice := int64(0)
	if g.NextSellLevel >= 0 {
		nextSellPrice = priceAtLevel(g.LowerPriceE6, g.UpperPriceE6, g.NumGrids, g.NextSellLevel)
	}
	stepPrice := (g.UpperPriceE6 - g.LowerPriceE6) / g.NumGrids

	var b strings.Builder
	b.WriteString("{")
	b.WriteString(ufmt.Sprintf(`"vaultId":%d,`, g.VaultID))
	b.WriteString(`"configured":true,`)
	b.WriteString(ufmt.Sprintf(`"vaultName":%s,`, jsonStr(snap.Name)))
	b.WriteString(ufmt.Sprintf(`"vaultStatus":%s,`, jsonStr(snap.Status)))
	b.WriteString(ufmt.Sprintf(`"delegated":%s,`, strconv.FormatBool(snap.Operator == botAddr && snap.OperatorKind == venue.OperatorKindBot)))
	b.WriteString(ufmt.Sprintf(`"botAddress":%s,`, jsonStr(botAddr.String())))
	b.WriteString(ufmt.Sprintf(`"botPkgPath":%s,`, jsonStr(botPkgPath)))
	b.WriteString(ufmt.Sprintf(`"leader":%s,`, jsonStr(g.Leader.String())))
	b.WriteString(ufmt.Sprintf(`"lowerPriceE6":%d,`, g.LowerPriceE6))
	b.WriteString(ufmt.Sprintf(`"upperPriceE6":%d,`, g.UpperPriceE6))
	b.WriteString(ufmt.Sprintf(`"stepPriceE6":%d,`, stepPrice))
	b.WriteString(ufmt.Sprintf(`"numGrids":%d,`, g.NumGrids))
	b.WriteString(ufmt.Sprintf(`"orderSizeBase":%d,`, g.OrderSizeBase))
	b.WriteString(ufmt.Sprintf(`"cooldownBlocks":%d,`, g.CooldownBlocks))
	b.WriteString(ufmt.Sprintf(`"active":%s,`, strconv.FormatBool(g.Active)))
	b.WriteString(ufmt.Sprintf(`"currentSpotPriceE6":%d,`, plan.SpotPriceE6))
	b.WriteString(ufmt.Sprintf(`"lastFilledLevel":%d,`, g.LastFilledLevel))
	b.WriteString(ufmt.Sprintf(`"nextBuyLevel":%d,`, g.NextBuyLevel))
	b.WriteString(ufmt.Sprintf(`"nextBuyPriceE6":%d,`, nextBuyPrice))
	b.WriteString(ufmt.Sprintf(`"nextSellLevel":%d,`, g.NextSellLevel))
	b.WriteString(ufmt.Sprintf(`"nextSellPriceE6":%d,`, nextSellPrice))
	b.WriteString(ufmt.Sprintf(`"lastTriggerBlock":%d,`, g.LastTriggerBlock))
	b.WriteString(ufmt.Sprintf(`"totalFills":%d,`, g.TotalFills))
	b.WriteString(ufmt.Sprintf(`"shouldStep":%s,`, strconv.FormatBool(plan.ShouldStep)))
	b.WriteString(ufmt.Sprintf(`"stepZeroForOne":%s,`, strconv.FormatBool(plan.ZeroForOne)))
	b.WriteString(ufmt.Sprintf(`"stepTargetLevel":%d,`, plan.TargetLevel))
	b.WriteString(ufmt.Sprintf(`"stepAmountIn":%d,`, plan.AmountIn))
	b.WriteString(ufmt.Sprintf(`"stepReason":%s`, jsonStr(plan.Reason)))

	if includeFills {
		b.WriteString(`,"fills":[`)
		for i, f := range g.Fills {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(ufmt.Sprintf(
				`{"id":%d,"blockHeight":%d,"timestamp":%d,"caller":%s,"zeroForOne":%s,"gridLevel":%d,"spotPriceE6":%d,"amountIn":%d,"amountOut":%d}`,
				f.ID, f.BlockHeight, f.Timestamp, jsonStr(f.Caller.String()),
				strconv.FormatBool(f.ZeroForOne), f.GridLevel, f.SpotPriceE6, f.AmountIn, f.AmountOut,
			))
		}
		b.WriteString("]")
	}
	b.WriteString("}")
	return b.String()
}

func padKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
}
