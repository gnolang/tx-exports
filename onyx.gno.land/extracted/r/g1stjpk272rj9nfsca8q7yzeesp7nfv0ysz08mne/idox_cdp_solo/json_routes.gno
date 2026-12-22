package idox_cdp_solo

import (
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

func renderCDPJSON() string {
	return ufmt.Sprintf(
		`{"total_ixc_debt":%d,"total_auto_repaid":%d,"bad_debt_buffer":%d,"max_single_mint":%d,"daily_mint_limit":%d,"daily_minted":%d,"global_debt_cap":%d,"mint_paused":%t,"vault_count":%d}`,
		totalDebt, totalAutoRepaid, badDebtBuffer,
		MaxSingleMint, DailyMintLimit, dailyMinted,
		GlobalDebtCap, mintPaused, vaults.Size(),
	)
}

func formatVaultJSON(v *Vault) string {
	colVal := int64(0)
	if priceOracle != nil {
		colVal, _ = priceOracle.ValueFullRangeLP(v.PoolPair, v.Liquidity)
	}
	return ufmt.Sprintf(
		`{"id":%d,"owner":"%s","pair":"%s","lp_position_id":%d,"liquidity":%d,"tick_lower":%d,"tick_upper":%d,"collateral_twap_val":%d,"debt_principal":%d,"auto_repaid":%d,"staked":%t,"closed":%t,"liquidated":%t}`,
		v.ID, v.Owner.String(), v.PoolPair, v.LPPositionID, v.Liquidity,
		v.TickLower, v.TickUpper, colVal, v.DebtPrincipal, v.AutoRepaidTotal,
		v.Staked, v.Closed, v.Liquidated,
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
