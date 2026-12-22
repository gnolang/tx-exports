package idox_cdp_solo

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// Immutable protocol risk & guardrail bounds (no admin setter).
const (
	GovDAOPath = "gno.land/r/gov/dao"

	AbsoluteMinTick  = int32(-887272)
	AbsoluteMaxTick  = int32(887272)
	FullRangeMinTick = int32(-887220) // 0.30% tier (spacing 60)
	FullRangeMaxTick = int32(887220)

	MinCRBps      = int64(16500) // 165% minimum collateral ratio to mint
	LiqCRBps      = int64(13000) // 130% liquidation threshold
	UnstakeFeeBps = int64(100)   // 1% GnoSwap staker unstaking fee buffer
	LiqPenaltyBps = int64(600)   // 6% liquidation penalty -> internal badDebtBuffer

	AutoRepayBps  = int64(8500) // 85% of harvested LP yield clears owner's debt
	BadDebtBufBps = int64(1500) // 15% retained inside realm as non-distributable buffer

	MaxSingleMint  = int64(100_000_000_000)   // 100k IXC per tx
	DailyMintLimit = int64(500_000_000_000)   // 500k IXC rolling 24h cap
	GlobalDebtCap  = int64(5_000_000_000_000) // 5M IXC global ceiling
	BlocksPerDay   = int64(43200)
)

type Vault struct {
	ID              uint64
	Owner           address
	PoolPair        string // e.g. "GNS/wugnot"
	LPPositionID    uint64
	Liquidity       int64 // Full-range LP liquidity L (used by TWAP pricer)
	TickLower       int32
	TickUpper       int32
	Staked          bool
	DebtPrincipal   int64 // Outstanding $IXC debt (6 decimals)
	AutoRepaidTotal int64 // Cumulative debt reduced by vault's own LP yield
	Closed          bool
	Liquidated      bool
}

var (
	vaultSeq        seqid.ID
	vaults          *avl.Tree // seqid string -> *Vault
	totalDebt       int64
	totalAutoRepaid int64
	badDebtBuffer   int64 // Internal, non-distributable solvency buffer
	dailyMinted     int64
	windowStartBk   int64
	mintPaused      bool // GovDAO-only emergency halt on NEW minting
)

// FullRangeBoundsForSpacing returns the exact full-range tick bounds for a GnoSwap tick spacing.
func FullRangeBoundsForSpacing(tickSpacing int32) (int32, int32, bool) {
	if tickSpacing <= 0 {
		return 0, 0, false
	}
	maxTick := (AbsoluteMaxTick / tickSpacing) * tickSpacing
	return -maxTick, maxTick, true
}

// IsGnoSwapFullRange checks whether (tickLower, tickUpper) matches any of GnoSwap's
// 4 canonical fee tiers (spacings 1, 10, 60, 200).
func IsGnoSwapFullRange(tickLower, tickUpper int32) bool {
	if tickLower != -tickUpper {
		return false
	}
	switch tickUpper {
	case 887272, 887270, 887220, 887200:
		return true
	default:
		return false
	}
}
