package crucible

// Verification status constants for registered realms.
const (
	StatusUnverified = "UNVERIFIED"
	StatusVerified   = "VERIFIED"
	StatusBroken     = "BROKEN"
)

// Challenge lifecycle constants.
const (
	ChallengeOpen      = "OPEN"
	ChallengeSolved    = "SOLVED"
	ChallengeCancelled = "CANCELLED"
)

// Submission verdict constants.
const (
	BreakPending  = "PENDING"
	BreakAccepted = "ACCEPTED"
	BreakRejected = "REJECTED"
)

// RealmRecord stores the verification passport of a Gno.land realm.
// Exported getters return RealmRecord by value to prevent aliased pointer mutation.
type RealmRecord struct {
	PkgPath         string
	Owner           address
	SourceHash      string
	RepoURL         string
	Status          string
	TrustScore      int
	TotalRuns       int
	PropertiesCount int
	InvariantsCount int
	ReportCount     int
	LastSeed        uint64
	LastReportHash  string
	LastShrunkTrace string
	UpdatedHeight   int64
}

// FuzzReport is an immutable on-chain Proof-of-Fuzzing attestation record.
type FuzzReport struct {
	ID              int64
	PkgPath         string
	Submitter       address
	SourceHash      string
	Seed            uint64
	Runs            int
	PropertiesCount int
	InvariantsCount int
	Passed          bool
	ShrunkTrace     string
	ReportHash      string
	Height          int64
}

// Challenge represents an escrowed ugnot Invariant Bounty staked by a realm author.
type Challenge struct {
	ID            int64
	TargetPkgPath string
	Creator       address
	InvariantDesc string
	SeedHint      string
	RewardUgnot   int64
	Status        string
	Winner        address
	WinningSubID  int64
	CreatedHeight int64
	ClosedHeight  int64
}

// BreakSubmission is a counterexample submitted by a hunter/auditor/AI agent
// attempting to falsify a Challenge's invariant.
type BreakSubmission struct {
	ID          int64
	ChallengeID int64
	Breaker     address
	Seed        uint64
	ShrunkTrace string
	ProofHash   string
	Verdict     string
	Note        string
	Height      int64
}

// BreakerStats tracks on-chain reputation for invariant hunters.
type BreakerStats struct {
	Address     address
	BreaksWon   int
	ReportsSent int
	EarnedUgnot int64
}
