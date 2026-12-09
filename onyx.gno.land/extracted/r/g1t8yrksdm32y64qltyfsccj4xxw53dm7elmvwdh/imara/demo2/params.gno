package demo2

// Protocol parameters (PRD §3). Constants on purpose: the live instance has no
// admin and no setter, so nobody can change these after deployment.
const (
	MCRBps                 uint64 = 15_000     // 150%
	BorrowFeeBps           uint64 = 50         // 0.5%, one-time
	RedemptionFeeBps       uint64 = 50         // 0.5% of GNOT redeemed
	LiquidatorBonusBps     uint64 = 50         // 0.5% of trove collateral
	LiquidationReserve     uint64 = 2_000_000  // 2 IMD (micro-IMD)
	MinNetDebt             uint64 = 10_000_000 // 10 IMD
	MaxRedeemTroves               = 20
	MaxLiquidationsPerCall        = 10
	OracleMinAttesters            = 3
	OracleMinPrice         uint64 = 10_000            // $0.0001 (8 decimals)
	OracleMaxPrice         uint64 = 1_000_000_000_000 // $10,000
	DemoPriceMaxAgeBlocks  int64  = 900
	IMDDecimals                   = 6
)
