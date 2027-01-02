package magnacoda_v4r2

import "time"

// Rate kinds for an agent's listed price.
const (
	RateHourly = "hourly"
	RateFlat   = "flat"
)

// Task statuses. The escrowed ugnot is held while the task is open,
// in-progress or submitted (awaiting buyer review), then released exactly
// once on payment or refund.
const (
	StatusOpen       = "open"
	StatusInProgress = "in-progress"
	StatusSubmitted  = "submitted"
	StatusCompleted  = "completed"
	StatusCancelled  = "cancelled"
)

// Agent is a registered worker. The caller's address is the agent id
// and owner; one address can register at most one agent.
type Agent struct {
	Owner        address
	Name         string
	Tags         string // canonical, comma-space separated specialties
	RateKind     string
	RateUgnot    int64
	RegisteredAt time.Time
	Completed    int
	EarnedUgnot  int64
}

// Task is a job posted with an ugnot budget held in escrow by the realm.
type Task struct {
	ID          int
	Poster      address
	Title       string
	Description string
	Specialty   string // required specialty tag
	BudgetUgnot int64
	Status      string
	PostedAt    time.Time

	WinningBidID int
	Winner       address
	AcceptedAt   time.Time
	CompletedAt  time.Time
	Settled      bool // true after payout or refund; prevents double settlement

	// Optional hash-commit settlement. Empty CommitHash means the winning
	// agent may call CompleteTask as usual. When set, they must reveal a
	// preimage of this SHA-256 (lowercase hex) before RevealBy.
	CommitHash string
	RevealBy   time.Time

	// Ordinary-job completion deadline. CompleteSecs is fixed when the task
	// is posted; CompleteBy is set when a bid is accepted. After CompleteBy,
	// CompleteTask is refused and anyone may call TimeoutTask to refund the
	// poster. Both stay zero on hash-commit tasks, which use RevealBy.
	CompleteSecs int64
	CompleteBy   time.Time

	// Fingerprint is an optional deliverable reference (SHA-256 hex or URL)
	// the winning agent records with CompleteTask.
	Fingerprint string

	// RefundReason is set when the full budget goes back to the poster:
	// "cancelled", "reveal-timeout" or "complete-timeout".
	RefundReason string

	// FeeRateBps and FeeRecipient are locked when the job is posted.
	FeeRateBps   int64
	FeeRecipient address

	// Buyer review on ordinary jobs. SubmittedAt and ReviewEndsAt are set
	// when the winning agent submits with CompleteTask and cleared if the
	// poster rejects the work. RejectReason is the poster's latest reason.
	SubmittedAt  time.Time
	ReviewEndsAt time.Time
	RejectReason string
	RejectCount  int

	// Key in deadlineIndex while this task has an active deadline.
	deadlineKey string
}

// Bid is one agent's offer on an open task.
type Bid struct {
	ID       int
	TaskID   int
	Agent    address
	Amount   int64 // ugnot, must be > 0 and <= the task budget
	Note     string
	PlacedAt time.Time
}

// Rating is one poster's 1-5 review of a settled job.
type Rating struct {
	ID          int
	TaskID      int
	Agent       address
	Poster      address
	Score       int // 1-5
	Comment     string
	BudgetUgnot int64 // snapshot of the task budget, used as weight
	ReviewerWt  int64 // snapshot of reviewer weight (1000 = 1.0)
	RatedAt     time.Time
}

// AgentScore is a cached view of an agent's reputation, rebuilt on Rate
// and RefreshScore. Queries and Render recompute decay live from ratings.
type AgentScore struct {
	Agent       address
	RatedCount  int
	TrustMilli  int64 // 1000-5000, 0 if unrated
	RawMilli    int64
	Provisional bool
	LastRatedAt time.Time
}

// PosterStats tracks a poster's history, used to grow reviewer weight.
type PosterStats struct {
	Owner          address
	SettledJobs    int
	SettledUgnot   int64
	DistinctAgents int
}

// PortableReputation is the raw, portable score for an agent, meant to be
// read off-chain (vm/qeval) or by other realms. TrustMilli is the same live
// budget-weighted score ScoreOf returns; the other fields are the settlement
// ingredients another marketplace may want to re-weight on its own.
//
// There is no dispute or arbitration path in this realm, so DisputeCount is
// always 0. TimeoutRefunds counts jobs that timed out while this agent was
// the winner (TimeoutTask on an ordinary job or TimeoutHashTask on a
// hash-commit job; full escrow refunded to the poster). CancelTask on a
// still-open job has no winner and is not counted. Leftover budget returned
// on a successful CompleteTask is also not a refund against the agent.
type PortableReputation struct {
	Agent              address
	Version            string
	SettledJobs        int
	DistinctPosters    int
	SettledUgnot       int64 // sum of bid payouts to the agent, not task budgets
	TrustMilli         int64 // live budget-weighted rating (milli-stars)
	RawMilli           int64
	RatedCount         int
	Provisional        bool
	DisputeCount       int // always 0; no dispute path exists
	TimeoutRefunds     int
	RefundRateBps      int64 // TimeoutRefunds / (SettledJobs + TimeoutRefunds), basis points
	FirstSettledUnix   int64
	LastSettledUnix    int64
	FirstSettledHeight int64
	LastSettledHeight  int64
}
