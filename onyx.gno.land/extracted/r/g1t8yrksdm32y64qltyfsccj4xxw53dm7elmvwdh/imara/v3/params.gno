package imara

// Protocol parameters. Most are constants that nobody can change. MCR, the
// brake, the borrow and redemption fees, the treasury share and the debt cap
// start at these values and can be changed only by the council, inside the
// limits in controls.gno, after the wait.
const (
	MCRBps                 uint64 = 17_500    // 175% at launch (Kene, 28 Dec 2026); council may change within limits
	BorrowFeeBps           uint64 = 50        // 0.5%, one-time
	RedemptionFeeBps       uint64 = 50        // 0.5% of GNOT redeemed
	LiquidatorBonusBps     uint64 = 50        // 0.5% of trove collateral
	LiquidationPenaltyBps    uint64 = 1_000 // pool-paid part: the pool takes debt + 10%; the shared-out part takes debt + (MCR - 100%)
	LiquidationReserve     uint64 = 500_000   // 0.5 IMD (micro-IMD)
	MinNetDebt             uint64 = 2_000_000 // 2 IMD
	MaxRedeemTroves               = 20
	MaxRedeemScan                 = 60 // loans looked at per redemption, unsafe ones included
	MaxLiquidationsPerCall        = 10
	OracleMinAttesters            = 2
	OracleMinPrice         uint64 = 10_000            // $0.0001 (8 decimals)
	OracleMaxPrice         uint64 = 1_000_000_000_000 // $10,000
	DemoPriceMaxAgeBlocks  int64  = 900
	IMDDecimals                   = 6
)
