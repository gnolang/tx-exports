package idox_cdp

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	GovDAOPath      = "gno.land/r/gov/dao"
	FullRangeMinTik = int32(-887220)
	FullRangeMaxTik = int32(887220)
	UnstakeFeeBps   = int64(100) // GnoSwap staker 1% unstaking fee
	LiqPenaltyBps   = int64(600) // 6% liquidation penalty (covers 1% unstake + slippage)
	BlocksPerDay    = int64(43200)
)

type CollateralTier uint8

const (
	TierStable       CollateralTier = iota // 125% min CR / 110% liq CR
	TierFullRangeLP                        // 165% min CR / 130% liq CR
	TierSingleAsset                        // 200% min CR / 150% liq CR
)

type DebtMode uint8

const (
	DebtModeMint DebtMode = iota // Phase 1: Minted $IXC
	DebtModePool                 // Phase 2: Native ugnot / stable pool credit line
)

type TierConfig struct {
	MinCRBps int64 // e.g. 16500 = 165%
	LiqCRBps int64 // e.g. 13000 = 130%
}

type Vault struct {
	ID               uint64
	Owner            address
	Tier             CollateralTier
	Mode             DebtMode
	PoolPair         string // e.g. "GNS/wugnot"
	LPPositionID     uint64
	TickLower        int32
	TickUpper        int32
	Staked           bool
	CollateralValue  int64 // Priced in uixc (6 decimals)
	DebtPrincipal    int64 // Outstanding $IXC debt
	NativeDebtUgnot  int64 // Phase 2: Outstanding native ugnot pool debt
	AutoRepaidTotal  int64 // Cumulative debt cleared by 50% LP yield
	Liquidated       bool
}

type MintGuard struct {
	MaxSingleMint  int64
	DailyMintLimit int64
	DailyMinted    int64
	WindowStartBk  int64
	GlobalDebtCap  int64
	Paused         bool
}

var (
	govAddr          address
	oracleAddr       address
	vaultSeq         seqid.ID
	vaults           *avl.Tree // seqid string -> *Vault
	totalDebt        int64
	pcvInsuranceRes  int64 // 50% of LP yield -> PCV Insurance / Gov reserves
	totalAutoRepaid  int64
	guard            MintGuard
	tierConfigs      map[CollateralTier]TierConfig
	poolLiquidity    int64     // Total ugnot deposited by LPs
	poolBorrowed     int64     // Total ugnot currently lent out
	lenderBalances   *avl.Tree // lender addr -> int64 ugnot
)
