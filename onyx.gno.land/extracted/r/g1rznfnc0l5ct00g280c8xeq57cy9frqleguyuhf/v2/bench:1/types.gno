package bench

// JobState is the lifecycle state of a job. Values are frozen once the realm
// is deployed because they are persisted on chain.
type JobState int

const (
	JobOpen      JobState = 0
	JobAssigned  JobState = 1
	JobSubmitted JobState = 2
	JobCompleted JobState = 3
	JobDisputed  JobState = 4
	JobCancelled JobState = 5
	JobAbandoned JobState = 6
)

// BidState is the lifecycle state of a bid. Values are frozen once the realm
// is deployed because they are persisted on chain.
type BidState int

const (
	BidActive    BidState = 0
	BidAccepted  BidState = 1
	BidRejected  BidState = 2
	BidWithdrawn BidState = 3
)

// Job is the canonical job record from docs/BENCH.md section 6. Amounts are
// int64 ugnot and every deadline is a block height.
type Job struct {
	ID                   int
	Client               address
	Title                string
	DescriptionHash      string
	Category             string
	Skills               string
	Budget               int64
	Escrow               int64
	BidDeadlineHeight    int64
	DeliveryDeadline     int64
	DeliveryWindowBlocks int64
	ReviewWindowBlocks   int64
	SubmittedHeight      int64
	DeliverableHash      string
	Arbiter              address
	State                JobState
	AcceptedBidID        int
	CreatedHeight        int64
	DisputeDeadline      int64
	DisputeReasonHash    string
}

// Bid is the canonical bid record from docs/BENCH.md section 6.
type Bid struct {
	ID            int
	JobID         int
	Freelancer    address
	Amount        int64
	Bond          int64
	PlanHash      string
	State         BidState
	CreatedHeight int64
}

// WorkRecord is the canonical portable work record from docs/BENCH.md section
// 6. It is written once, at settlement.
type WorkRecord struct {
	JobID           int
	Client          address
	Freelancer      address
	Amount          int64
	DeliverableHash string
	CompletedHeight int64
	Outcome         string
	Late            bool
}

// Stats holds lifetime marketplace counters. Like every stored struct, the
// field layout is frozen once the realm is deployed; only the values change.
// The counters are maintained incrementally so no view has to scan all jobs.
type Stats struct {
	JobsPosted         int64
	JobsCompleted      int64
	JobsDisputed       int64
	JobsAbandoned      int64
	JobsCancelled      int64
	OpenJobs           int64
	TotalPaid          int64
	TotalBondForfeited int64
}

// ProfileAgg aggregates one address's marketplace activity. Client fields
// count jobs the address posted; freelancer fields count settled deliveries.
type ProfileAgg struct {
	ClientJobs       int64
	ClientPaid       int64
	FreelancerJobs   int64
	FreelancerEarned int64
	FreelancerLate   int64
	Disputes         int64
}

// ThreadAnchor is one on-chain commitment to the head of a job's off-chain
// message thread. Messages link to their predecessor by hash, so a single head
// commits to the whole history before it.
type ThreadAnchor struct {
	Head   string
	By     address
	Height int64
}

// UserProfile is the self-declared marketplace identity for an address. All
// strings are bounded by SetProfile and the layout is frozen at deploy.
type UserProfile struct {
	Name          string
	Bio           string
	Skills        string
	Rate          int64
	Available     bool
	UpdatedHeight int64
}
