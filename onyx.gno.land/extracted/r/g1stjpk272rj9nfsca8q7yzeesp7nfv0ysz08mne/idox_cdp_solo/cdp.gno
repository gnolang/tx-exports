package idox_cdp_solo

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	ixc_token "gno.land/r/g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne/ixc_token_solo"
)

func init(cur realm) {
	vaults = avl.NewTree()
}

// GovDAOPauseNewMinting is the sole governance action: it can halt NEW minting
// during extreme market stress, but can never block repayments, closures, or liquidations.
func GovDAOPauseNewMinting(cur realm, paused bool) {
	if cur.Previous().PkgPath() != GovDAOPath {
		panic("unauthorized: GovDAO required")
	}
	mintPaused = paused
	chain.Emit("cdp_mint_pause_toggled", "paused", strconv.FormatBool(paused))
}

func DepositFullRangeLP(
	cur realm,
	poolPair string,
	positionID uint64,
	liquidity int64,
	tickLower int32,
	tickUpper int32,
) uint64 {
	if !IsGnoSwapFullRange(tickLower, tickUpper) {
		panic("rejected: only full-range GnoSwap LP NFTs accepted")
	}
	if liquidity <= 0 {
		panic("liquidity must be positive")
	}
	if priceOracle == nil {
		panic("TWAP oracle not initialized")
	}
	if val, err := priceOracle.ValueFullRangeLP(poolPair, liquidity); err != nil || val <= 0 {
		panic("oracle failed to price full-range LP position")
	}

	owner := cur.Previous().Address()
	if lpCustodyAdapter != nil {
		if err := lpCustodyAdapter.LockPosition(cur, owner, poolPair, positionID, tickLower, tickUpper); err != nil {
			panic("custody lock failed: " + err.Error())
		}
	}

	id := uint64(vaultSeq.Next())
	v := &Vault{
		ID:           id,
		Owner:        owner,
		PoolPair:     poolPair,
		LPPositionID: positionID,
		Liquidity:    liquidity,
		TickLower:    tickLower,
		TickUpper:    tickUpper,
		Staked:       true,
	}
	vaults.Set(strconv.FormatUint(id, 10), v)
	chain.Emit("cdp_lp_deposited", "vault_id", strconv.FormatUint(id, 10), "pair", poolPair)
	return id
}

func BorrowIXC(cur realm, vaultID uint64, amount int64) {
	if mintPaused {
		panic("guardrail blocked: new IXC minting is paused")
	}
	if amount <= 0 || amount > MaxSingleMint {
		panic("guardrail blocked: invalid amount or exceeds MaxSingleMint")
	}
	v := mustActiveVault(vaultID)
	if v.Owner != cur.Previous().Address() {
		panic("unauthorized: caller is not vault owner")
	}

	now := runtime.ChainHeight()
	if now-windowStartBk >= BlocksPerDay {
		windowStartBk = now
		dailyMinted = 0
	}
	if dailyMinted+amount > DailyMintLimit {
		panic("guardrail blocked: exceeds rolling 24h DailyMintLimit")
	}
	if totalDebt+amount > GlobalDebtCap {
		panic("guardrail blocked: exceeds GlobalDebtCap")
	}

	colVal := mustLiveCollateralValue(v)
	newDebt := v.DebtPrincipal + amount
	if (colVal*10000)/newDebt < MinCRBps {
		panic("insufficient collateral ratio for requested IXC mint")
	}

	v.DebtPrincipal = newDebt
	dailyMinted += amount
	totalDebt += amount

	ixc_token.Mint(cross(cur), v.Owner, amount)
	chain.Emit("cdp_ixc_minted", "vault_id", strconv.FormatUint(vaultID, 10), "amount", strconv.FormatInt(amount, 10))
}

// RepayIXC burns caller's IXC to reduce vault debt. Never blocked by mintPaused.
func RepayIXC(cur realm, vaultID uint64, amount int64) int64 {
	if amount <= 0 {
		panic("repay amount must be positive")
	}
	v := mustActiveVault(vaultID)
	if v.DebtPrincipal == 0 {
		panic("vault has no outstanding debt")
	}
	repay := amount
	if repay > v.DebtPrincipal {
		repay = v.DebtPrincipal
	}

	caller := cur.Previous().Address()
	ixc_token.Burn(cross(cur), caller, repay)
	v.DebtPrincipal -= repay
	totalDebt -= repay

	chain.Emit("cdp_ixc_repaid", "vault_id", strconv.FormatUint(vaultID, 10), "amount", strconv.FormatInt(repay, 10))
	return repay
}

// CloseVault unlocks and returns the owner's LP NFT once debt reaches zero. Never blocked by mintPaused.
func CloseVault(cur realm, vaultID uint64) {
	v := mustActiveVault(vaultID)
	if v.Owner != cur.Previous().Address() {
		panic("unauthorized: caller is not vault owner")
	}
	if v.DebtPrincipal != 0 {
		panic("cannot close vault with outstanding IXC debt")
	}
	v.Staked = false
	v.Closed = true
	if lpCustodyAdapter != nil {
		if err := lpCustodyAdapter.ReleasePosition(cur, v.Owner, v.LPPositionID); err != nil {
			panic("custody release failed: " + err.Error())
		}
	}
	chain.Emit("cdp_vault_closed", "vault_id", strconv.FormatUint(vaultID, 10))
}

// HarvestAndRepay routes 85% of a vault's harvested LP rewards to clear its own debt
// and retains 15% strictly inside badDebtBuffer (non-distributable solvency reserve).
// Note: Wire r/gnoswap/router swap-to-IXC + ixc_token.Burn before live mainnet harvests.
func HarvestAndRepay(cur realm, vaultID uint64, harvestedValue int64) (repaid int64, toBuffer int64) {
	if harvestedValue <= 0 {
		panic("harvestedValue must be positive")
	}
	v := mustActiveVault(vaultID)
	if !v.Staked {
		panic("vault LP is not staked")
	}

	toBuffer = (harvestedValue * BadDebtBufBps) / 10000
	repaid = harvestedValue - toBuffer
	if repaid > v.DebtPrincipal {
		toBuffer += repaid - v.DebtPrincipal
		repaid = v.DebtPrincipal
	}

	v.DebtPrincipal -= repaid
	v.AutoRepaidTotal += repaid
	totalDebt -= repaid
	totalAutoRepaid += repaid
	badDebtBuffer += toBuffer

	chain.Emit("cdp_yield_repaid", "vault_id", strconv.FormatUint(vaultID, 10), "repaid", strconv.FormatInt(repaid, 10))
	return repaid, toBuffer
}

// LiquidateVault unstakes and unwinds an undercollateralized LP position using live TWAP pricing.
// Accounts for GnoSwap's 100 bps unstaking fee and routes liquidation penalty strictly to badDebtBuffer.
func LiquidateVault(cur realm, vaultID uint64) (seized int64, unstakeFee int64) {
	v := mustActiveVault(vaultID)
	if v.DebtPrincipal == 0 {
		panic("vault has no debt to liquidate")
	}

	colVal := mustLiveCollateralValue(v)
	if (colVal*10000)/v.DebtPrincipal >= LiqCRBps {
		panic("vault is healthy: above liquidation CR")
	}

	unstakeFee = (colVal * UnstakeFeeBps) / 10000
	netCollateral := colVal - unstakeFee
	penalty := (v.DebtPrincipal * LiqPenaltyBps) / 10000
	seized = v.DebtPrincipal + penalty
	if seized > netCollateral {
		seized = netCollateral
	}

	if seized > v.DebtPrincipal {
		badDebtBuffer += seized - v.DebtPrincipal
	} else if shortfall := v.DebtPrincipal - seized; shortfall > 0 {
		if badDebtBuffer >= shortfall {
			badDebtBuffer -= shortfall
		} else {
			badDebtBuffer = 0
		}
	}

	totalDebt -= v.DebtPrincipal
	v.DebtPrincipal = 0
	v.Staked = false
	v.Liquidated = true

	if lpCustodyAdapter != nil {
		if err := lpCustodyAdapter.ReleasePosition(cur, cur.Previous().Address(), v.LPPositionID); err != nil {
			panic("custody unwind failed: " + err.Error())
		}
	}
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

func mustActiveVault(id uint64) *Vault {
	v := mustVault(id)
	if v.Closed || v.Liquidated {
		panic("vault is closed or liquidated")
	}
	return v
}

func mustLiveCollateralValue(v *Vault) int64 {
	if priceOracle == nil {
		panic("TWAP oracle not initialized")
	}
	val, err := priceOracle.ValueFullRangeLP(v.PoolPair, v.Liquidity)
	if err != nil || val <= 0 {
		panic("oracle unavailable or returned invalid valuation")
	}
	return val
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
		"# $IXC Autonomous LP Vaults (Standalone GnoSwap CDP)\n\n"+
			"_Overcollateralized, non-pegged protocol credit units minted solely against full-range GnoSwap LP NFTs. Decoupled from idox_pools._\n\n"+
			"- **Total $IXC Debt:** %d uixc\n"+
			"- **Auto-Repaid by Vault LP Yield:** %d uixc\n"+
			"- **Internal Bad-Debt Buffer:** %d uixc\n"+
			"- **New Minting Paused:** %t\n",
		totalDebt, totalAutoRepaid, badDebtBuffer, mintPaused,
	)
}
