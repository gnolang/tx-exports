package hireling

// Parameters (PRD section 5, testnet demo values). Amounts are ugnot, times are
// seconds, Bps are basis points.
const (
	MinSelfStake       int64 = 10_000_000 // 10 GNOT
	MinVouch           int64 = 1_000_000  // 1 GNOT
	DiversityThreshold int64 = 1_000_000  // 1 GNOT (testnet demo)
	DiversityCap       int   = 5          // vouchers
	MinJobPrice        int64 = 100_000    // 0.1 GNOT (testnet demo)
	DisputeDepositBps  int64 = 1_000      // 10%
	MinDisputeDeposit  int64 = 100_000    // 0.1 GNOT (testnet demo)

	AcceptWindow    int64 = 2 * 86_400  // 2 days
	DefaultDeadline int64 = 7 * 86_400  // 7 days
	MaxDeadline     int64 = 30 * 86_400 // 30 days
	DisputeWindow   int64 = 3 * 86_400  // 3 days
	VoteWindow      int64 = 5 * 86_400  // 5 days
	UnbondDelay     int64 = 7 * 86_400  // 7 days
	VouchWarmup     int64 = 3 * 86_400  // 3 days
	CouncilTimelock int64 = 3 * 86_400  // 3 days

	SlashJobMultiplier int64 = 2     // job collateral = 2 x job price
	VoucherSlashBps    int64 = 1_000 // 10% limit of each voucher cut
	FeeOwnerBps        int64 = 8_000 // 80%
	FeeVoucherBps      int64 = 1_500 // 15%
	FeeTreasuryBps     int64 = 500   // 5%
	StrikeLimit        int   = 3
	MinVotes           int   = 2 // PRD 9.5: matching votes needed for a verdict

	MaxBrief    int = 2048
	MaxResult   int = 4096
	MaxEvidence int = 2048
	MaxName     int = 32  // PRD §5.2 #21, NFR-06
	MaxDesc     int = 280 // PRD §5.2 #21, NFR-06

	MaxWaitingJobs int = 20 // per agent, jobs not accepted yet (PRD §5.2 #36)
)
