package dropproof

import (
	"errors"
	"strconv"
	"strings"
	"time"
)

const denom = "ugnot"

const (
	maxTitleLen     = 80
	maxDescLen      = 2000
	maxMilestones   = 10
	maxFileNameLen  = 200
	maxRefLen       = 500
	maxNoteLen      = 1000
	maxReasonLen    = 500
	maxRevisions    = 3
	maxSubmissions  = maxRevisions + 1
	maxEvents       = 200
	maxFileSize     = int64(1) << 40 // 1 TiB, only a sanity bound
	maxAmount int64 = 1_000_000_000_000_000 // 1 billion GNOT per milestone

	// The minimums are short so the flows can be shown live on testnet; the
	// app suggests days, not minutes.
	minReview   = 10 * time.Minute
	maxReview   = 60 * 24 * time.Hour
	minDeadline = 10 * time.Minute
	maxDeadline = 365 * 24 * time.Hour
)

var (
	ErrBadTitle           = errors.New("dropproof: title must be 1 to 80 characters")
	ErrBadDescription     = errors.New("dropproof: description is too long (max 2000)")
	ErrBadFreelancer      = errors.New("dropproof: freelancer must be a valid g1 address")
	ErrBadArbiter         = errors.New("dropproof: arbiter must be a valid g1 address or empty")
	ErrSameParty          = errors.New("dropproof: client, freelancer and arbiter must be different addresses")
	ErrBadReviewWindow    = errors.New("dropproof: review window must look like 3d, 48h or 30m, between 10 minutes and 60 days")
	ErrBadMilestones      = errors.New("dropproof: milestones must be 1 to 10 entries of title:amount:deadline separated by ;")
	ErrBadMilestoneTitle  = errors.New("dropproof: milestone title must be 1 to 80 characters without ; or :")
	ErrBadAmount          = errors.New("dropproof: milestone amount must be a whole number of ugnot between 1 and 1 billion GNOT")
	ErrBadDeadline        = errors.New("dropproof: milestone deadline must look like 7d, 36h or 30m, between 10 minutes and 365 days")
	ErrUnknownProject     = errors.New("dropproof: unknown project")
	ErrUnknownMilestone   = errors.New("dropproof: unknown milestone")
	ErrNotClient          = errors.New("dropproof: only the client can do this")
	ErrNotFreelancer      = errors.New("dropproof: only the freelancer can do this")
	ErrNotParty           = errors.New("dropproof: only the client or the freelancer can do this")
	ErrNotArbiter         = errors.New("dropproof: only the project's arbiter can do this")
	ErrNotDisputeOpener   = errors.New("dropproof: only whoever opened the dispute can withdraw it")
	ErrNotProposed        = errors.New("dropproof: project is no longer waiting for acceptance")
	ErrNotActive          = errors.New("dropproof: project must be accepted by the freelancer before funding")
	ErrWrongState         = errors.New("dropproof: milestone is not in a state that allows this")
	ErrNotUserCall        = errors.New("dropproof: funding must come directly from a user transaction")
	ErrWrongAmount        = errors.New("dropproof: send exactly the milestone amount in ugnot")
	ErrBadFileName        = errors.New("dropproof: file name must be 1 to 200 characters")
	ErrBadHash            = errors.New("dropproof: sha256 must be 64 hex characters")
	ErrBadSize            = errors.New("dropproof: file size is out of range")
	ErrBadReference       = errors.New("dropproof: reference is too long (max 500)")
	ErrBadNote            = errors.New("dropproof: note is too long (max 1000)")
	ErrBadReason          = errors.New("dropproof: reason must be 1 to 500 characters")
	ErrTooManyRevisions   = errors.New("dropproof: changes were already requested 3 times; approve, dispute or settle")
	ErrTooManySubmissions = errors.New("dropproof: too many submissions for this milestone")
	ErrTooEarly           = errors.New("dropproof: the waiting period has not ended yet")
	ErrBadSplit           = errors.New("dropproof: split must be between 0 and the milestone amount")
	ErrNoOffer            = errors.New("dropproof: no split has been proposed")
	ErrOwnOffer           = errors.New("dropproof: the other side must accept your proposal")
	ErrOfferChanged       = errors.New("dropproof: the proposal changed; review it again")
)

// parseMilestones reads "title:amount:deadline;title:amount:deadline".
// Splitting from the right keeps the parsing unambiguous.
func parseMilestones(s string) []*Milestone {
	s = strings.TrimSpace(s)
	if s == "" {
		panic(ErrBadMilestones)
	}
	parts := strings.Split(s, ";")
	if len(parts) > maxMilestones {
		panic(ErrBadMilestones)
	}
	var ms []*Milestone
	for i, part := range parts {
		fields := strings.Split(part, ":")
		if len(fields) != 3 {
			panic(ErrBadMilestones)
		}
		title := strings.TrimSpace(fields[0])
		mustText(title, 1, maxTitleLen, ErrBadMilestoneTitle)
		amount, err := strconv.ParseInt(strings.TrimSpace(fields[1]), 10, 64)
		if err != nil || amount <= 0 || amount > maxAmount {
			panic(ErrBadAmount)
		}
		deadline, err := parseDuration(fields[2], minDeadline, maxDeadline)
		if err != nil {
			panic(ErrBadDeadline)
		}
		ms = append(ms, &Milestone{
			Index:    i,
			Title:    title,
			Amount:   amount,
			Deadline: deadline,
			State:    StatePending,
		})
	}
	return ms
}

// parseDuration reads "30m", "12h" or "7d" and checks it is within bounds.
func parseDuration(s string, min, max time.Duration) (time.Duration, error) {
	s = strings.TrimSpace(strings.ToLower(s))
	if len(s) < 2 {
		return 0, ErrBadDeadline
	}
	unit := s[len(s)-1]
	n, err := strconv.Atoi(s[:len(s)-1])
	if err != nil || n <= 0 {
		return 0, ErrBadDeadline
	}
	var d time.Duration
	switch unit {
	case 'm':
		d = time.Minute
	case 'h':
		d = time.Hour
	case 'd':
		d = 24 * time.Hour
	default:
		return 0, ErrBadDeadline
	}
	if int64(n) > int64(max/d) {
		return 0, ErrBadDeadline
	}
	d = time.Duration(n) * d
	if d < min || d > max {
		return 0, ErrBadDeadline
	}
	return d, nil
}

// normalizeHash accepts 64 hex characters in either case and returns them
// in lowercase.
func normalizeHash(s string) (string, bool) {
	s = strings.ToLower(strings.TrimSpace(s))
	if len(s) != 64 {
		return "", false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return "", false
		}
	}
	return s, true
}

// mustText checks a length range in bytes and rejects control characters
// other than newlines and tabs.
func mustText(s string, min, max int, err error) {
	if len(s) < min || len(s) > max {
		panic(err)
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < 0x20 && c != '\n' && c != '\t' || c == 0x7f {
			panic(err)
		}
	}
	if err == ErrBadMilestoneTitle && strings.ContainsAny(s, ";:") {
		panic(err)
	}
}

func projectKey(id int) string {
	s := strconv.Itoa(id)
	if len(s) < 10 {
		s = strings.Repeat("0", 10-len(s)) + s
	}
	return s
}

func formatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac+1_000_000, 10)[1:]
		f = strings.TrimRight(f, "0")
		s += "." + f
	}
	return s + " GNOT"
}

func formatDuration(d time.Duration) string {
	day := 24 * time.Hour
	switch {
	case d%day == 0:
		return strconv.FormatInt(int64(d/day), 10) + "d"
	case d%time.Hour == 0:
		return strconv.FormatInt(int64(d/time.Hour), 10) + "h"
	default:
		return strconv.FormatInt(int64(d/time.Minute), 10) + "m"
	}
}
