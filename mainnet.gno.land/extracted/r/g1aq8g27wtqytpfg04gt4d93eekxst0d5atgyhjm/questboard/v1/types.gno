package questboard

import (
	"strconv"
	"strings"
	"time"
)

// Quest statuses.
const (
	StatusOpen      = "open"      // waiting for an adventurer (or bids)
	StatusClaimed   = "claimed"   // an adventurer is working on it
	StatusSubmitted = "submitted" // proof submitted, waiting for the patron
	StatusDisputed  = "disputed"  // reviewers are voting
	StatusPaid      = "paid"      // accepted (or won in dispute), adventurer paid
	StatusRefunded  = "refunded"  // dispute lost, patron refunded
	StatusCancelled = "cancelled" // patron cancelled before anyone claimed it
)

// Proof kinds a patron can require.
const (
	ProofAny     = "any"
	ProofLink    = "link"
	ProofCommit  = "commit"
	ProofPackage = "package"
)

const (
	minReward      int64 = 100_000 // 0.1 GNOT
	maxTitle             = 100
	maxDescription       = 4000
	maxProof             = 300
	maxReason            = 500
	maxBids              = 20
	maxDeadlineHrs int64 = 24 * 90
	reviewersPer         = 3
	disputeWindow        = 72 * time.Hour // time a rejected adventurer has to dispute
)

// Event is one line of a quest's on-chain history.
type Event struct {
	At   time.Time
	Text string
}

// Dispute is a 3-reviewer vote on a submission.
type Dispute struct {
	OpenedAt  time.Time
	Reviewers []address
	Votes     map[string]bool // reviewer addr -> true = pay adventurer, false = refund patron
	Decided   bool
	PayOut    bool
}

// Quest is a funded job on the board. The reward sits in this realm's
// balance until the work is accepted, refunded or cancelled.
type Quest struct {
	ID          uint64
	Title       string
	Description string
	Reward      int64 // ugnot held in escrow
	Patron      address
	Adventurer  address
	ProofKind   string
	Bidding     bool
	Bids        []address
	Proof       string
	Deadline    time.Time
	CreatedAt   time.Time
	SubmittedAt time.Time
	Status      string

	// Set by Reject: the adventurer may dispute while the quest is unclaimed.
	LastRejected  address
	LastRejectAt  time.Time
	RejectReason  string
	RejectedProof string

	FeePaid int64
	Dispute *Dispute
	History []Event
}

func (q *Quest) log(text string) {
	q.History = append(q.History, Event{At: time.Now(), Text: text})
}

func (q *Quest) hasBid(a address) bool {
	for _, b := range q.Bids {
		if b == a {
			return true
		}
	}
	return false
}

// Final reports whether the quest is in a terminal state.
func (q *Quest) Final() bool {
	return q.Status == StatusPaid || q.Status == StatusRefunded || q.Status == StatusCancelled
}

// Reviewer is someone who can be drawn to judge disputes.
type Reviewer struct {
	Addr   address
	Active bool
	Votes  int // votes cast
	Agreed int // votes on the winning side
}

// Accuracy is the share of this reviewer's votes that matched the outcome.
func (r *Reviewer) Accuracy() int {
	if r.Votes == 0 {
		return 0
	}
	return r.Agreed * 100 / r.Votes
}

func idKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	return strings.Repeat("0", 10-len(s)) + s
}

func isHex(s string) bool {
	for _, c := range s {
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
			return false
		}
	}
	return true
}

// validateProof enforces the proof kind the patron asked for.
func validateProof(kind, proof string) {
	if proof == "" {
		panic("proof is empty")
	}
	if len(proof) > maxProof {
		panic("proof is too long")
	}
	if strings.ContainsAny(proof, " \n\t") {
		panic("proof must not contain spaces")
	}
	switch kind {
	case ProofAny:
	case ProofLink:
		if !strings.HasPrefix(proof, "https://") {
			panic("proof must be an https:// link")
		}
	case ProofCommit:
		sha := len(proof) >= 7 && len(proof) <= 40 && isHex(proof)
		url := strings.HasPrefix(proof, "https://") && strings.Contains(proof, "/commit")
		if !sha && !url {
			panic("proof must be a commit hash or a commit URL")
		}
	case ProofPackage:
		if !(strings.HasPrefix(proof, "gno.land/p/") || strings.HasPrefix(proof, "gno.land/r/")) {
			panic("proof must be a gno package path like gno.land/p/<ns>/<name>")
		}
	default:
		panic("unknown proof kind")
	}
}

func validKind(kind string) bool {
	return kind == ProofAny || kind == ProofLink || kind == ProofCommit || kind == ProofPackage
}
