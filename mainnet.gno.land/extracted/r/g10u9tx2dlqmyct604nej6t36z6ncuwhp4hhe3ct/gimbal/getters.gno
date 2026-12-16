package gimbal

import (
	"strings"
	"time"

	"gno.land/p/g10u9tx2dlqmyct604nej6t36z6ncuwhp4hhe3ct/gimbal"
	"gno.land/p/nt/ufmt/v0"
	pl "gno.land/r/gnoswap/pool"
)

func livePoolTicks(poolKey string, window uint32) (int32, int32, string, bool) {
	sqrtStr, err := pl.GetSlot0SqrtPriceX96(poolKey)
	if err != nil {
		return 0, 0, "0", false
	}
	spot, err := pl.GetSlot0Tick(poolKey)
	if err != nil {
		return 0, 0, sqrtStr, false
	}
	cums, _, err := pl.Observe(poolKey, []uint32{window, 0})
	if err != nil {
		return spot, spot, sqrtStr, true
	}
	twap, err := gimbal.ComputeTwapTick(cums, window)
	if err != nil {
		return spot, spot, sqrtStr, true
	}
	return spot, twap, sqrtStr, true
}

// oracleReady reports whether GnoSwap can serve the vault's TWAP right now.
// Deposit, Compound and Rebalance revert while it cannot (GNOSWAP-POOL-025);
// Withdraw never needs it.
func oracleReady(poolKey string, window uint32) bool {
	_, _, err := pl.Observe(poolKey, []uint32{window, 0})
	return err == nil
}

func vaultPositionAmounts(e *VaultEntry, sqrtStr string) (int64, int64) {
	if e.state.PositionID == 0 || e.state.Liquidity.IsZero() {
		return e.idle0, e.idle1
	}
	sqrtP, err := gimbal.ParseU256(sqrtStr)
	if err != nil {
		return e.idle0, e.idle1
	}
	sqrtPa, err := gimbal.TickToSqrtPriceX96(e.state.Lower)
	if err != nil {
		return e.idle0, e.idle1
	}
	sqrtPb, err := gimbal.TickToSqrtPriceX96(e.state.Upper)
	if err != nil {
		return e.idle0, e.idle1
	}
	p0, p1, err := gimbal.AmountsForLiquidity(sqrtP, sqrtPa, sqrtPb, e.state.Liquidity)
	if err != nil {
		return e.idle0, e.idle1
	}
	return e.idle0 + p0, e.idle1 + p1
}

// CanRebalance checks whether a vault satisfies TWAP safety, cooldown, and range drift triggers.
func CanRebalance(vaultID uint64) (bool, string) {
	e := mustVault(vaultID)
	if e.state.PositionID == 0 {
		return false, "no active position yet"
	}
	spot, twap, _, ok := livePoolTicks(e.poolKey, e.state.Config.Window)
	if !ok || !oracleReady(e.poolKey, e.state.Config.Window) {
		return false, "pool oracle unavailable"
	}
	now := time.Now().Unix()
	if err := gimbal.CheckRebalanceSafety(spot, twap, e.state.Config.MaxDeviation, e.state.LastRebalance, now, e.state.Config.Cooldown); err != nil {
		return false, err.Error()
	}
	if _, _, move := e.state.Policy.ComputeRange(twap, twap, e.state.Config.TickSpacing, e.state.Lower, e.state.Upper); !move {
		return false, "5-min average within trigger"
	}
	newLo, newHi, should := e.state.Policy.ComputeRange(spot, twap, e.state.Config.TickSpacing, e.state.Lower, e.state.Upper)
	if !should {
		return false, "spot within hysteresis band"
	}
	if twap < newLo || twap >= newHi {
		return false, "new range would exclude the 5-min average"
	}
	if _, _, again := e.state.Policy.ComputeRange(twap, twap, e.state.Config.TickSpacing, newLo, newHi); again {
		return false, "new range too far from the 5-min average"
	}
	return true, ufmt.Sprintf("rebalance ready -> [%d, %d]", newLo, newHi)
}

// PreviewDeposit computes the optimal swap direction/amount and estimated shares for a deposit.
func PreviewDeposit(vaultID uint64, amt0, amt1 int64) (bool, int64, int64) {
	e := mustVault(vaultID)
	_, _, sqrtStr, ok := livePoolTicks(e.poolKey, e.state.Config.Window)
	if !ok {
		return true, 0, 0
	}
	sqrtP, err := gimbal.ParseU256(sqrtStr)
	if err != nil {
		return true, 0, 0
	}
	sqrtPa, err := gimbal.TickToSqrtPriceX96(e.state.Lower)
	if err != nil {
		return true, 0, 0
	}
	sqrtPb, err := gimbal.TickToSqrtPriceX96(e.state.Upper)
	if err != nil {
		return true, 0, 0
	}
	dir, swapIn, estOut, err := gimbal.OptimalRebalanceSwap(amt0, amt1, sqrtP, sqrtPa, sqrtPb, e.fee, routerFee())
	if err != nil {
		return true, 0, 0
	}
	return dir, swapIn, estOut
}

func jsonEscape(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	s = strings.ReplaceAll(s, "\n", `\n`)
	s = strings.ReplaceAll(s, "\r", `\r`)
	s = strings.ReplaceAll(s, "\t", `\t`)
	return s
}

// GetVaultJSON returns machine-readable JSON for one vault and its live GnoSwap ticks.
func GetVaultJSON(vaultID uint64) string {
	e := mustVault(vaultID)
	spot, twap, sqrtStr, _ := livePoolTicks(e.poolKey, e.state.Config.Window)
	tot0, tot1 := vaultPositionAmounts(e, sqrtStr)
	canReb, reason := CanRebalance(vaultID)
	inRange := e.state.Lower <= spot && spot < e.state.Upper

	hist := "["
	for i, h := range e.state.History {
		if i > 0 {
			hist += ","
		}
		hist += ufmt.Sprintf(
			`{"time":%d,"posId":%d,"spot":%d,"twap":%d,"lower":%d,"upper":%d}`,
			h.Time, h.ID, h.Spot, h.Twap, h.Lower, h.Upper,
		)
	}
	hist += "]"

	return ufmt.Sprintf(
		`{"id":%d,"name":"%s","symbol":"%s","realmAddr":"%s","poolKey":"%s","token0":"%s","token1":"%s","policy":"%s","policyDesc":"%s","pendingPolicy":"%s","pendingAt":%d,"posId":%d,"lower":%d,"upper":%d,"spot":%d,"twap":%d,"inRange":%t,"liquidity":"%s","totalSupply":%d,"amount0":%d,"amount1":%d,"idle0":%d,"idle1":%d,"totalFees0":%d,"totalFees1":%d,"rebalances":%d,"canRebalance":%t,"rebalanceNote":"%s","maxDeviation":%d,"cooldown":%d,"oracleReady":%t,"history":%s}`,
		e.id, jsonEscape(e.name), jsonEscape(e.token.GetSymbol()), realmAddr.String(),
		jsonEscape(e.poolKey), jsonEscape(e.token0), jsonEscape(e.token1),
		jsonEscape(e.policy), jsonEscape(policyDesc(e.policy)), jsonEscape(e.pendingPolicy), e.pendingAt,
		e.state.PositionID, e.state.Lower, e.state.Upper, spot, twap, inRange,
		e.state.Liquidity.String(), e.state.TotalSupply, tot0, tot1, e.idle0, e.idle1,
		e.totalFees0, e.totalFees1, e.rebalances, canReb, jsonEscape(reason),
		e.state.Config.MaxDeviation, e.state.Config.Cooldown, oracleReady(e.poolKey, e.state.Config.Window), hist,
	)
}

// VaultCount lets readers fetch vaults one by one, so a vault whose strategy fails can be skipped.
func VaultCount() int { return len(vaults) }

// GetAllVaultsJSON returns a JSON array of all vaults in the realm.
func GetAllVaultsJSON() string {
	out := "["
	for i := range vaults {
		if i > 0 {
			out += ","
		}
		out += GetVaultJSON(uint64(i))
	}
	out += "]"
	return out
}
