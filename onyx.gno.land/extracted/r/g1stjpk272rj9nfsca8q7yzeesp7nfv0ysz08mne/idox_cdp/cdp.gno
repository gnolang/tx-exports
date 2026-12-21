package idox_cdp

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	ixc_token "gno.land/r/g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne/ixc_token"
)

func init(cur realm) {
	govAddr = cur.Previous().Address()
	if govAddr == "" {
		govAddr = cur.Address()
	}
	oracleAddr = govAddr
	vaults = avl.NewTree()
	guard = MintGuard{
		MaxSingleMint:  100_000_000_000,   // 100k IXC per tx
		DailyMintLimit: 500_000_000_000,   // 500k IXC per 24h
		GlobalDebtCap:  5_000_000_000_000, // 5M IXC global cap
	}
	tierConfigs = map[CollateralTier]TierConfig{
		TierStable:      {MinCRBps: 12500, LiqCRBps: 11000},
		TierFullRangeLP: {MinCRBps: 16500, LiqCRBps: 13000},
		TierSingleAsset: {MinCRBps: 20000, LiqCRBps: 15000},
	}
}

func isGov(cur realm) bool {
	return cur.Previous().PkgPath() == GovDAOPath || cur.Previous().Address() == govAddr
}

func GovSetGuard(cur realm, maxSingle, dailyLimit, globalCap int64, paused bool) {
	if !isGov(cur) {
		panic("unauthorized: GovDAO required")
	}
	guard.MaxSingleMint = maxSingle
	guard.DailyMintLimit = dailyLimit
	guard.GlobalDebtCap = globalCap
	guard.Paused = paused
}

func DepositFullRangeLP(
	cur realm,
	poolPair string,
	positionID uint64,
	tickLower int32,
	tickUpper int32,
	collateralValue int64,
) uint64 {
	if tickLower != FullRangeMinTik || tickUpper != FullRangeMaxTik {
		panic("rejected: only full-range GnoSwap LP NFTs accepted as collateral")
	}
	if collateralValue <= 0 {
		panic("collateralValue must be positive")
	}
	id := uint64(vaultSeq.Next())
	v := &Vault{
		ID:              id,
		Owner:           cur.Previous().Address(),
		Tier:            TierFullRangeLP,
		Mode:            DebtModeMint,
		PoolPair:        poolPair,
		LPPositionID:    positionID,
		TickLower:       tickLower,
		TickUpper:       tickUpper,
		Staked:          true, // Staked in r/gnoswap/staker/v1
		CollateralValue: collateralValue,
	}
	vaults.Set(strconv.FormatUint(id, 10), v)
	chain.Emit("cdp_lp_deposited", "vault_id", strconv.FormatUint(id, 10), "pair", poolPair)
	return id
}

func BorrowIXC(cur realm, vaultID uint64, amount int64) {
	if guard.Paused {
		panic("guardrail blocked: CDP minting is paused")
	}
	if amount <= 0 || amount > guard.MaxSingleMint {
		panic("guardrail blocked: invalid amount or exceeds MaxSingleMint")
	}
	v := mustVault(vaultID)
	if v.Owner != cur.Previous().Address() {
		panic("unauthorized: caller is not vault owner")
	}
	if v.Liquidated {
		panic("vault is liquidated")
	}

	now := runtime.ChainHeight()
	if now-guard.WindowStartBk >= BlocksPerDay {
		guard.WindowStartBk = now
		guard.DailyMinted = 0
	}
	if guard.DailyMinted+amount > guard.DailyMintLimit {
		panic("guardrail blocked: exceeds rolling 24h DailyMintLimit")
	}
	if totalDebt+amount > guard.GlobalDebtCap {
		panic("guardrail blocked: exceeds GlobalDebtCap")
	}

	newDebt := v.DebtPrincipal + amount
	cfg := tierConfigs[v.Tier]
	if (v.CollateralValue*10000)/newDebt < cfg.MinCRBps {
		panic("insufficient collateral ratio for requested IXC borrow")
	}

	v.DebtPrincipal = newDebt
	guard.DailyMinted += amount
	totalDebt += amount
	ixc_token.Mint(cross(cur), v.Owner, amount)
	chain.Emit("cdp_ixc_borrowed", "vault_id", strconv.FormatUint(vaultID, 10), "amount", strconv.FormatInt(amount, 10))
}

// HarvestAndRouteYield implements the reworked ION 50/50 split:
// 50% auto-repays the borrower's IXC debt; 50% funds PCV Insurance / Gov reserves.
func HarvestAndRouteYield(cur realm, vaultID uint64, harvestedValue int64) (repaid int64, toPCV int64) {
	if harvestedValue <= 0 {
		panic("harvestedValue must be positive")
	}
	v := mustVault(vaultID)
	if v.Liquidated || !v.Staked {
		panic("vault not active/staked")
	}

	half := harvestedValue / 2
	toPCV = harvestedValue - half
	repaid = half
	if repaid > v.DebtPrincipal {
		excess := repaid - v.DebtPrincipal
		repaid = v.DebtPrincipal
		v.CollateralValue += excess // Surplus yield pads collateral once debt hits 0
	}

	v.DebtPrincipal -= repaid
	v.AutoRepaidTotal += repaid
	totalDebt -= repaid
	totalAutoRepaid += repaid
	pcvInsuranceRes += toPCV

	chain.Emit("cdp_yield_routed", "vault_id", strconv.FormatUint(vaultID, 10), "repaid", strconv.FormatInt(repaid, 10))
	return repaid, toPCV
}

func UpdateCollateralPrice(cur realm, vaultID uint64, newCollateralValue int64) {
	if !isGov(cur) && cur.Previous().Address() != oracleAddr {
		panic("unauthorized: oracle or GovDAO required")
	}
	v := mustVault(vaultID)
	v.CollateralValue = newCollateralValue
}

// LiquidateVault atomically unstakes the LP NFT (accounting for GnoSwap's 100 bps fee),
// clears bad debt, and leaves idox_pools RWA facilities untouched.
func LiquidateVault(cur realm, vaultID uint64) (seized int64, unstakeFee int64) {
	v := mustVault(vaultID)
	if v.Liquidated || v.DebtPrincipal == 0 {
		panic("vault not liquidatable")
	}
	cfg := tierConfigs[v.Tier]
	if (v.CollateralValue*10000)/v.DebtPrincipal >= cfg.LiqCRBps {
		panic("vault is healthy: above liquidation CR")
	}

	unstakeFee = (v.CollateralValue * UnstakeFeeBps) / 10000
	netCollateral := v.CollateralValue - unstakeFee
	penalty := (v.DebtPrincipal * LiqPenaltyBps) / 10000
	seized = v.DebtPrincipal + penalty
	if seized > netCollateral {
		seized = netCollateral
	}

	totalDebt -= v.DebtPrincipal
	v.DebtPrincipal = 0
	v.CollateralValue = netCollateral - seized
	v.Staked = false
	v.Liquidated = true

	chain.Emit("cdp_vault_liquidated", "vault_id", strconv.FormatUint(vaultID, 10))
	return seized, unstakeFee
}

func mustVault(id uint64) *Vault {
	raw := vaults.Get(strconv.FormatUint(id, 10))
	if raw == nil {
		panic("vault not found")
	}
	return raw.(*Vault)
}

func Render(path string) string {
	if path == "json/cdp" {
		return renderCDPJSON()
	}
	if path == "json/vaults" {
		return renderVaultsJSON()
	}
	if strings.HasPrefix(path, "json/vault/") {
		return renderVaultJSON(strings.TrimPrefix(path, "json/vault/"))
	}
	return ufmt.Sprintf(
		"# IDOX CDP — Self-Repaying LP Vaults ($IXC)\n\n- **Total $IXC Debt:** %d\n- **Auto-Repaid by LP Yield:** %d\n- **PCV Insurance Reserve:** %d\n- **Native Pool Liquidity:** %d ugnot (%d available)\n- **Paused:** %t\n",
		totalDebt, totalAutoRepaid, pcvInsuranceRes, poolLiquidity, AvailablePoolLiquidity(), guard.Paused,
	)
}

func RepayIXC(cur realm, vaultID uint64, amount int64) {
	if amount <= 0 {
		panic("repay amount must be positive")
	}
	v := mustVault(vaultID)
	if v.Liquidated {
		panic("vault is liquidated")
	}
	if amount > v.DebtPrincipal {
		amount = v.DebtPrincipal
	}
	caller := cur.Previous().Address()
	ixc_token.Burn(cross(cur), caller, amount)
	v.DebtPrincipal -= amount
	totalDebt -= amount
	chain.Emit("cdp_ixc_repaid", "vault_id", strconv.FormatUint(vaultID, 10), "amount", strconv.FormatInt(amount, 10))
}
