package bench

import (
	"chain/runtime"
)

const (
	// UgnotDenom is the only coin denomination this slice handles.
	UgnotDenom = "ugnot"
	// MinBond is 1 GNOT in ugnot. The bond is max(amount/10, MinBond).
	MinBond int64 = 1000000
	// MaxBudget caps a single job budget at 1e15 ugnot.
	MaxBudget int64 = 1000000000000000
	// MaxWindowBlocks caps any bidding, delivery or review window.
	MaxWindowBlocks int64 = 100000
	// MaxTitleLen is the byte length bound for a job title.
	MaxTitleLen = 128
	// MaxSkillsLen is the byte length bound for the skills field.
	MaxSkillsLen = 256
	// MaxCategoryLen is the byte length bound for a job category.
	MaxCategoryLen = 32
	// MaxNameLen is the byte length bound for a user profile display name.
	MaxNameLen = 32
	// MaxBioLen is the byte length bound for a user profile bio.
	MaxBioLen = 512
	// MaxBidsPerJob is the hard cap on bids recorded for one job. It bounds
	// storage and the losing-bond refund loop in AcceptBid.
	MaxBidsPerJob = 50
	// MaxPageSize is the hard cap for every paginated view.
	MaxPageSize = 100
	// MaxThreadAnchors bounds the anchored heads kept per job thread.
	MaxThreadAnchors = 64
	// maxInt64 is used for explicit height overflow checks.
	maxInt64 int64 = 9223372036854775807
)

var (
	jobs             map[int]*Job
	bids             map[int]*Bid
	bidsByJob        map[int][]int
	workRecords      map[int]*WorkRecord
	workIDsByAddress map[address][]int
	bidIDsByAddress  map[address][]int
	jobIDs           []int
	nextJobID        int
	nextBidID        int
	stats            *Stats
	profiles         map[address]*ProfileAgg
	userProfiles     map[address]*UserProfile
	profileAddresses []address
	threadAnchors    map[int][]*ThreadAnchor
)

// ensureInit lazily creates the storage roots. Gno persists these roots across
// transactions, so later calls see the existing maps.
func ensureInit() {
	if jobs == nil {
		jobs = make(map[int]*Job)
	}
	if bids == nil {
		bids = make(map[int]*Bid)
	}
	if bidsByJob == nil {
		bidsByJob = make(map[int][]int)
	}
	if workRecords == nil {
		workRecords = make(map[int]*WorkRecord)
	}
	if workIDsByAddress == nil {
		workIDsByAddress = make(map[address][]int)
	}
	if bidIDsByAddress == nil {
		bidIDsByAddress = make(map[address][]int)
	}
	if stats == nil {
		stats = &Stats{}
	}
	if profiles == nil {
		profiles = make(map[address]*ProfileAgg)
	}
	if userProfiles == nil {
		userProfiles = make(map[address]*UserProfile)
	}
	if threadAnchors == nil {
		threadAnchors = make(map[int][]*ThreadAnchor)
	}
}

// profileFor returns the aggregate for addr, creating it on first use.
func profileFor(addr address) *ProfileAgg {
	p := profiles[addr]
	if p == nil {
		p = &ProfileAgg{}
		profiles[addr] = p
	}
	return p
}

// recordDispute counts one dispute for the job and for both parties. It is
// called exactly once per job: a disputed job can only settle afterwards.
func recordDispute(job *Job) {
	stats.JobsDisputed++
	profileFor(job.Client).Disputes++
	profileFor(acceptedBid(job).Freelancer).Disputes++
}

// isValidUTF8 reports whether s is well-formed UTF-8. Stored user text must be
// valid so the JSON views always round-trip.
func isValidUTF8(s string) bool {
	i := 0
	for i < len(s) {
		c := s[i]
		if c < 0x80 {
			i++
			continue
		}
		size := 0
		minSecond := byte(0x80)
		maxSecond := byte(0xbf)
		switch {
		case c >= 0xc2 && c <= 0xdf:
			size = 2
		case c == 0xe0:
			size, minSecond = 3, 0xa0
		case c == 0xed:
			// Excludes UTF-16 surrogates.
			size, maxSecond = 3, 0x9f
		case c >= 0xe1 && c <= 0xef:
			size = 3
		case c == 0xf0:
			size, minSecond = 4, 0x90
		case c == 0xf4:
			// Excludes code points above U+10FFFF.
			size, maxSecond = 4, 0x8f
		case c >= 0xf1 && c <= 0xf3:
			size = 4
		default:
			return false
		}
		if i+size > len(s) {
			return false
		}
		if s[i+1] < minSecond || s[i+1] > maxSecond {
			return false
		}
		for j := 2; j < size; j++ {
			if s[i+j] < 0x80 || s[i+j] > 0xbf {
				return false
			}
		}
		i += size
	}
	return true
}

// isLowerHex64 reports whether s is exactly 64 lowercase hexadecimal chars.
func isLowerHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c >= '0' && c <= '9' {
			continue
		}
		if c >= 'a' && c <= 'f' {
			continue
		}
		return false
	}
	return true
}

// isValidWindow reports whether a window is positive and bounded.
func isValidWindow(w int64) bool {
	return w > 0 && w <= MaxWindowBlocks
}

// addHeight adds a bounded window to a height and panics on overflow.
func addHeight(h, w int64) int64 {
	if h > maxInt64-w {
		panic(ErrHeightOverflow)
	}
	return h + w
}

// bondFor returns the fixed commitment bond for a bid amount.
func bondFor(amount int64) int64 {
	b := amount / 10
	if b < MinBond {
		return MinBond
	}
	return b
}

// isCustodyJobState reports whether a job still holds its accepted bond.
func isCustodyJobState(s JobState) bool {
	return s == JobAssigned || s == JobSubmitted || s == JobDisputed
}

// reviewDeadline returns the height at which a submitted job can be settled
// by the freelancer through the review timeout. Zero means no submission.
func reviewDeadline(job *Job) int64 {
	if job.SubmittedHeight <= 0 {
		return 0
	}
	return addHeight(job.SubmittedHeight, job.ReviewWindowBlocks)
}

// submittedLate reports whether the work was submitted after the delivery
// deadline. Abandoned jobs and jobs with no submission are never late.
func submittedLate(job *Job) bool {
	if job.SubmittedHeight <= 0 || job.DeliveryDeadline <= 0 {
		return false
	}
	return job.SubmittedHeight > job.DeliveryDeadline
}

// splitEscrow divides escrow by basis points. The client share is rounded
// down so the two shares always sum to escrow exactly. Whole and remainder
// parts are multiplied separately to keep the product inside int64 even at
// MaxBudget.
func splitEscrow(escrow, clientShareBps int64) (client, freelancer int64) {
	whole := escrow / 10000 * clientShareBps
	part := escrow % 10000 * clientShareBps / 10000
	client = whole + part
	freelancer = escrow - client
	return
}

// acceptedBid returns the accepted bid of a job, or panics if the stored job
// and bid state disagree.
func acceptedBid(job *Job) *Bid {
	bid := bids[job.AcceptedBidID]
	if bid == nil || bid.JobID != job.ID || bid.State != BidAccepted {
		panic(ErrInternalState)
	}
	return bid
}

// boolString renders a bool for JSON and event attributes.
func boolString(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

// clampLimit clamps a view page size into 1..MaxPageSize.
func clampLimit(limit int) int {
	if limit < 1 {
		return 1
	}
	if limit > MaxPageSize {
		return MaxPageSize
	}
	return limit
}

// jobStateName renders a JobState as a stable lowercase string for JSON views.
func jobStateName(s JobState) string {
	switch s {
	case JobOpen:
		return "open"
	case JobAssigned:
		return "assigned"
	case JobSubmitted:
		return "submitted"
	case JobCompleted:
		return "completed"
	case JobDisputed:
		return "disputed"
	case JobCancelled:
		return "cancelled"
	case JobAbandoned:
		return "abandoned"
	default:
		return "unknown"
	}
}

// bidStateName renders a BidState as a stable lowercase string for JSON views.
func bidStateName(s BidState) string {
	switch s {
	case BidActive:
		return "active"
	case BidAccepted:
		return "accepted"
	case BidRejected:
		return "rejected"
	case BidWithdrawn:
		return "withdrawn"
	default:
		return "unknown"
	}
}

// chainHeight returns the current block height.
func chainHeight() int64 {
	return runtime.ChainHeight()
}
