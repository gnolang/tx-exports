package vespar

// Native GNOT denomination constants (1 GNOT = 1,000,000 ugnot).
const (
	DenomUGNOT       = "ugnot"
	UGNOTPerGNOT     = 1_000_000
	WithdrawTimelock = 7 * 24 * 60 * 60 // 7 days in seconds
	JudgeCount       = 3
	JudgeQuorum      = 2 // 2 of 3 judges required
)

// BountyStatus represents the lifecycle state of a bug bounty.
type BountyStatus string

const (
	BountyStatusActive          BountyStatus = "ACTIVE"
	BountyStatusWithdrawPending BountyStatus = "WITHDRAW_PENDING"
	BountyStatusClosed          BountyStatus = "CLOSED"
)

// ReportStatus represents the lifecycle state of a committed vulnerability report.
type ReportStatus string

const (
	ReportStatusCommitted ReportStatus = "COMMITTED"
	ReportStatusPaid      ReportStatus = "Paid"
	ReportStatusDisputed  ReportStatus = "DISPUTED"
	ReportStatusResolved  ReportStatus = "RESOLVED"
	ReportStatusRejected  ReportStatus = "REJECTED"
)

// DisputeStatus represents the lifecycle state of an escalated bug report dispute.
type DisputeStatus string

const (
	DisputeStatusOpen     DisputeStatus = "OPEN"
	DisputeStatusResolved DisputeStatus = "RESOLVED"
	DisputeStatusRejected DisputeStatus = "REJECTED"
)

// Bounty holds the escrowed funds and metadata for a protocol's bug bounty program.
type Bounty struct {
	ID                  uint64
	Owner               address
	Title               string
	Rules               string
	LockedAmount        int64 // locked balance in ugnot
	SeverityTiers       string
	WithdrawRequestedAt int64 // Unix timestamp; 0 if no withdrawal requested
	CreatedAt           int64 // Unix timestamp
	Status              BountyStatus
}

// Report stores a bug hunter's timestamped SHA-256 commit-reveal proof and payout outcome.
type Report struct {
	ID           uint64
	BountyID     uint64
	Hacker       address
	CommitHash   string // 64-character lowercase hex SHA-256 hash
	SubmittedAt  int64  // Unix timestamp
	Status       ReportStatus
	RevealedText string // populated if hacker calls RevealAndDispute
	PaidAmount   int64  // ugnot paid out via ApproveAndPay or JudgeVote
}

// JudgeVoteRecord captures a single trusted judge's decision on an open dispute.
type JudgeVoteRecord struct {
	Approve      bool
	PayoutAmount int64
	VotedAt      int64
}

// Dispute tracks a revealed vulnerability report awaiting 2-of-3 judge arbitration.
type Dispute struct {
	ReportID       uint64
	BountyID       uint64
	Hacker         address
	RevealedText   string
	OpenedAt       int64
	Votes          map[address]JudgeVoteRecord
	Status         DisputeStatus
	ResolvedPayout int64
}
