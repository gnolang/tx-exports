package idox_cdp

import (
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

func renderCDPJSON() string {
	return ufmt.Sprintf(
		`{"total_ixc_debt":%d,"total_auto_repaid":%d,"pcv_insurance_reserve":%d,"pool_liquidity_ugnot":%d,"pool_borrowed_ugnot":%d,"available_pool_ugnot":%d,"max_single_mint":%d,"daily_mint_limit":%d,"daily_minted":%d,"global_debt_cap":%d,"paused":%t,"vault_count":%d}`,
		totalDebt, totalAutoRepaid, pcvInsuranceRes,
		poolLiquidity, poolBorrowed, AvailablePoolLiquidity(),
		guard.MaxSingleMint, guard.DailyMintLimit, guard.DailyMinted,
		guard.GlobalDebtCap, guard.Paused, vaults.Size(),
	)
}

func formatVaultJSON(v *Vault) string {
	return ufmt.Sprintf(
		`{"id":%d,"owner":"%s","tier":%d,"mode":%d,"pool_pair":"%s","lp_position_id":%d,"tick_lower":%d,"tick_upper":%d,"staked":%t,"collateral_value":%d,"ixc_debt":%d,"native_debt_ugnot":%d,"auto_repaid_total":%d,"liquidated":%t}`,
		v.ID, v.Owner.String(), uint8(v.Tier), uint8(v.Mode), v.PoolPair,
		v.LPPositionID, v.TickLower, v.TickUpper, v.Staked,
		v.CollateralValue, v.DebtPrincipal, v.NativeDebtUgnot,
		v.AutoRepaidTotal, v.Liquidated,
	)
}

func renderVaultJSON(idStr string) string {
	raw := vaults.Get(idStr)
	if raw == nil {
		return `{"error":"vault not found"}`
	}
	return formatVaultJSON(raw.(*Vault))
}

func renderVaultsJSON() string {
	var sb strings.Builder
	sb.WriteString(`{"vaults":[`)
	first := true
	vaults.Iterate("", "", func(_ string, val any) bool {
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString(formatVaultJSON(val.(*Vault)))
		return false
	})
	sb.WriteString(`]}`)
	return sb.String()
}
