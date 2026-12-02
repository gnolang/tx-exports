package aegisledger

import (
	"gno.land/p/g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je/evidence"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	// Evidence consensus lifecycle states.
	StatusPending  = "PENDING"
	StatusVerified = "VERIFIED"
	StatusRejected = "REJECTED"
	StatusDisputed = "DISPUTED"
	StatusExpired  = "EXPIRED"

	// Quorum thresholds (H1: submission is completely separate from review;
	// submitter carries 0 review votes, so 2 independent accredited reviewers are required).
	// Supporting verification (2) + independent non-overlapping dispute (2) on a single claim
	// requires at least MinOperationalReviewers (4) active independent reviewers.
	ReviewerQuorum          = 2
	RejectThreshold         = 2
	DisputeThreshold        = 2
	MinOperationalReviewers = 4

	// Timeouts & bounded operational capacities (H2: immutable history is unbounded).
	DisputeWindowBlocks         int64 = 1000
	PendingExpiryBlocks         int64 = 2000
	MaxPendingPerProtocol       int   = 50
	MaxPendingPerAuthor         int   = 5
	MaxActiveSignalsPerProtocol int   = 100

	// Pagination caps (M4: bounded read gas on Render and JSON queries).
	DefaultPageSize = 20
	MaxPageSize     = 50

	// Input byte caps.
	MaxHandleLen    = 32
	MaxBioLen       = 200
	MaxNameLen      = 80
	MaxCategoryLen  = 40
	MaxRationaleLen = 240

	// Reputation bounds (governs submitter Signal Weight in [5000..10000] bps).
	InitialReputation int64 = 100
	MinReputation     int64 = 10
	MaxReputation     int64 = 500

	// MaxInvertedFDV is used to construct ascending AVL sort keys for descending FDV order.
	// Exceeds MaxBaseFDVUSD * 1.25 (1.25e12).
	MaxInvertedFDV int64 = 2000000000000 // 2e12
)

// VerifierProfile tracks an address's role, reputation, and evidence history.
type VerifierProfile struct {
	Addr               address
	Handle             string
	Bio                string
	IsGenesis          bool
	IsReviewer         bool // True iff accredited to cast binding AttestEvidence / ChallengeVerified votes
	Reputation         int64
	SubmittedCount     int
	VerifiedCount      int // Currently active VERIFIED submissions (decremented if later DISPUTED)
	RejectedCount      int
	DisputedCount      int
	AttestationCount   int
	RegisteredHeight   int64
	repIndexKey        string // Secondary index key in verifiersByRep
}

// SignalWeightBps converts submitter reputation [10..500] into a valuation signal weight in
// [5000..10000] bps. Note: this weights valuation signal impact, not reviewer vote tally.
func (v *VerifierProfile) SignalWeightBps() int64 {
	if v == nil || v.Reputation >= InitialReputation {
		return evidence.BpsScale
	}
	if v.Reputation <= MinReputation {
		return 5000
	}
	return 5000 + ((v.Reputation-MinReputation)*5000)/(InitialReputation-MinReputation)
}

// VoteRecord stores one independent reviewer's attestation, rejection, or dispute vote.
type VoteRecord struct {
	Voter     address
	Support   bool
	Rationale string
	Height    int64
}

// EvidenceRecord is an immutable sealed evidence package plus its consensus metadata.
type EvidenceRecord struct {
	Seq             seqid.ID
	ResolvedSeq     seqid.ID // Monotonic sequence assigned when entering VERIFIED (for active signal replay order)
	ID              string   // Human-readable display ID (e.g. "ev-000001")
	IsGenesis       bool
	Envelope        evidence.Envelope
	Seal            string
	Submitter       address
	Status          string
	CreatedHeight   int64
	ResolvedHeight  int64
	SupportCount    int
	RejectCount     int
	DisputeCount    int
	FrozenWeightBps int64 // M1: frozen submitter signal weight captured at VERIFIED time
	FrozenShiftBps  int64 // M1: frozen TGE shift captured at VERIFIED time
	Archived        bool  // H2: true once folded into ProtocolRecord.FinalizedTGEBps after dispute window closed
	Votes           *avl.Tree // key: voter addr string -> *VoteRecord
	Disputers       *avl.Tree // key: disputer addr string -> *VoteRecord
}

// ProtocolRecord stores a DeFi protocol's baseline fundamentals and live evidence-adjusted valuation.
type ProtocolRecord struct {
	Slug                string
	Name                string
	Category            string
	IsGenesis           bool // M3/N2: distinguishes Genesis-Benchmark vs Community-Declared
	Creator             address
	CreatedHeight       int64
	BaseFDVUSD          int64
	Factors             evidence.ValuationFactors
	InitialTGEBps       int64
	FinalizedTGEBps     int64 // H2: TGE baseline incorporating archived finalized signals
	ArchivedSignalCount int
	InitialFDVUSD       int64
	Current             evidence.ValuationResult
	UpdatedHeight       int64

	// Separated O(log N) AVL trees (H2 + M4 + L5):
	AllHistory       *avl.Tree // key: rec.Seq.Binary() -> evidenceID (unbounded lifetime history)
	PendingQueue     *avl.Tree // key: rec.Seq.Binary() -> evidenceID (bounded <= MaxPendingPerProtocol)
	ActiveSignals    *avl.Tree // key: rec.ResolvedSeq.Binary() -> evidenceID (bounded <= MaxActiveSignalsPerProtocol)
	ValuationHistory *avl.Tree // key: ev.Seq.Binary() -> *ValuationEvent (per-protocol O(pageSize) reads)

	fdvIndexKey string // Secondary index key in protocolsByFDV
}

// ValuationEvent records every immutable valuation recalculation or dispute rollback.
type ValuationEvent struct {
	Seq             seqid.ID
	ID              string
	IsGenesis       bool
	ProtocolSlug    string
	EvidenceID      string
	Seal            string
	Reason          string // "VERIFIED" or "DISPUTED_ROLLBACK"
	FrozenWeightBps int64
	FrozenShiftBps  int64
	BeforeTGEBps    int64
	AfterTGEBps     int64
	BeforeFDVUSD    int64
	AfterFDVUSD     int64
	Height          int64
}
