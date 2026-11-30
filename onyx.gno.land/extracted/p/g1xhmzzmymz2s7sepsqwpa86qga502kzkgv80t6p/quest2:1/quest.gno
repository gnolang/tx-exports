// Package quest holds the pure lifecycle rules for Questboard quests.
//
// The package is deliberately free of storage and coin handling: every
// decision is a function of the quest record, the actor, the action and
// the current block height, so the whole state machine can be tested
// deterministically. The realm supplies storage, callers and coins, and
// must apply a transition in the same transaction that moves any coins,
// so a reward can never be paid twice.
package quest2

import "strings"

// Status is the lifecycle state of a quest.
type Status int

const (
	Open Status = iota
	Claimed
	Submitted
	Paid
	Cancelled
	Expired
)

func (s Status) String() string {
	switch s {
	case Open:
		return "open"
	case Claimed:
		return "claimed"
	case Submitted:
		return "submitted"
	case Paid:
		return "paid"
	case Cancelled:
		return "cancelled"
	case Expired:
		return "expired"
	}
	return "unknown"
}

// Terminal reports whether the status is final. Terminal quests never
// transition again.
func (s Status) Terminal() bool {
	return s == Paid || s == Cancelled || s == Expired
}

// Action is a lifecycle transition a caller attempts on a quest.
type Action int

const (
	Claim Action = iota
	Submit
	Approve
	Reject
	Cancel
	Expire
	ResolveTimeout
)

// Field limits and lifecycle bounds. Length limits are BYTE limits
// (len of the string), not character counts.
const (
	MaxTitleLen   = 80
	MaxDescLen    = 500
	MaxProofLen   = 200
	MaxRejections = 2

	// MaxQuestDuration bounds deadline - current height at posting,
	// and MaxReviewPeriod bounds the review window. At Onyx's ~3s
	// blocks, 1,000,000 blocks is roughly five weeks. The bounds keep
	// every height the realm later computes (deadline, review
	// deadline) far from int64 overflow.
	MaxQuestDuration = 1000000
	MaxReviewPeriod  = 1000000
)

// Quest is one board entry. Reward is in ugnot and is held in escrow by
// the realm from posting until a terminal transition releases it.
type Quest struct {
	ID             uint64
	Poster         address
	Claimant       address
	Title          string
	Description    string
	Reward         int64
	Status         Status
	CreatedHeight  int64
	Deadline       int64 // last height at which claim and submit are valid
	ReviewPeriod   int64 // blocks the poster has to review a submission
	SubmittedHeight int64
	ReviewDeadline int64 // first height at which ResolveTimeout opens is this + 1
	Proof          string
	Rejections     int
}

// Receipt is the permanent record written when a quest is paid. It is
// settlement history: it proves the poster accepted the work and the
// realm paid the claimant, nothing more.
type Receipt struct {
	QuestID  uint64
	Poster   address
	Claimant address
	Reward   int64
	Height   int64
	Proof    string
}

// Stats aggregates one address's settlement history.
type Stats struct {
	Completed   int   // quests paid to this address as claimant
	Earned      int64 // total ugnot earned as claimant
	Funded      int   // quests posted by this address
	FundedTotal int64 // total ugnot committed as poster
}

// ValidateNew checks the parameters of a new quest at height h. It
// returns "" when the parameters are acceptable, else a short reason.
func ValidateNew(title, desc string, reward, deadline, reviewPeriod, h int64) string {
	if len(strings.TrimSpace(title)) == 0 {
		return "title is empty"
	}
	if len(title) > MaxTitleLen {
		return "title too long"
	}
	if len(desc) > MaxDescLen {
		return "description too long"
	}
	if reward <= 0 {
		return "reward must be positive"
	}
	if deadline <= h {
		return "deadline must be in the future"
	}
	if deadline-h > MaxQuestDuration {
		return "deadline too far in the future"
	}
	if reviewPeriod <= 0 {
		return "review period must be positive"
	}
	if reviewPeriod > MaxReviewPeriod {
		return "review period too long"
	}
	return ""
}

// Guard returns "" when actor may perform action on q at height h, and
// a short reason otherwise. One deadline convention applies throughout:
// actions are valid while h <= deadline, and the expiry and timeout
// paths open when h > deadline (resp. h > review deadline).
func Guard(q *Quest, action Action, actor address, h int64) string {
	if q == nil {
		return "quest is nil"
	}
	if q.Status.Terminal() {
		return "quest is closed"
	}
	switch action {
	case Claim:
		if q.Status != Open {
			return "quest is not open"
		}
		if actor == q.Poster {
			return "poster cannot claim their own quest"
		}
		if h > q.Deadline {
			return "quest deadline has passed"
		}
	case Submit:
		if q.Status != Claimed {
			return "quest is not claimed"
		}
		if actor != q.Claimant {
			return "only the claimant can submit"
		}
		if h > q.Deadline {
			return "quest deadline has passed"
		}
	case Approve:
		if q.Status != Submitted {
			return "quest is not submitted"
		}
		if actor != q.Poster {
			return "only the poster can approve"
		}
	case Reject:
		if q.Status != Submitted {
			return "quest is not submitted"
		}
		if actor != q.Poster {
			return "only the poster can reject"
		}
		if q.Rejections >= MaxRejections {
			return "rejection limit reached"
		}
		if h > q.Deadline {
			return "quest deadline has passed"
		}
	case Cancel:
		if q.Status != Open {
			return "only an open quest can be cancelled"
		}
		if actor != q.Poster {
			return "only the poster can cancel"
		}
	case Expire:
		if q.Status != Open && q.Status != Claimed {
			return "quest cannot expire now"
		}
		if h <= q.Deadline {
			return "quest deadline has not passed"
		}
	case ResolveTimeout:
		if q.Status != Submitted {
			return "quest is not submitted"
		}
		if actor != q.Claimant {
			return "only the claimant can resolve a timeout"
		}
		if h <= q.ReviewDeadline {
			return "review period is still running"
		}
	default:
		return "unknown action"
	}
	return ""
}
