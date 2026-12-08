// Package escrow provides reusable state machine logic for bounty escrow.
package escrow

import (
	"errors"
	"regexp"
	"strings"
)

// Status represents the current state of a bounty.
type Status int

const (
	StatusOpen Status = iota
	StatusClaimed
	StatusSubmitted
	StatusPaid
	StatusCancelled
	StatusExpired
)

// MaxRejections is how many times a poster may reject a submission.
// The 1st rejection sends the bounty back to Claimed for a retry.
// The 2nd (max) rejection releases the worker and re-opens the bounty.
const MaxRejections = 2

// MinReward is the minimum bounty reward, in ugnot (0.001 GNOT).
const MinReward int64 = 1_000_000

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "Open"
	case StatusClaimed:
		return "Claimed"
	case StatusSubmitted:
		return "Submitted"
	case StatusPaid:
		return "Paid"
	case StatusCancelled:
		return "Cancelled"
	case StatusExpired:
		return "Expired"
	default:
		return "Unknown"
	}
}

// Bounty represents a task with payment held in escrow.
type Bounty struct {
	ID              string
	Poster          string
	Title           string
	Description     string
	Reward          int64
	Worker          string
	SubmissionURL   string
	SubmissionNote  string
	RejectionReason string
	Status          Status
	CreatedAt       int64
	ClaimDeadline   int64
	ReviewDeadline  int64
	Tags            []string
	RejectionCount  int
	FirstClaimedAt  int64
}

// Reputation tracks a user's history.
type Reputation struct {
	Posted       int
	Completed    int
	TotalEarned  int64
	TotalPaidOut int64
}

// Validation errors
var (
	ErrTitleTooShort      = errors.New("title must be 3-80 characters")
	ErrDescriptionTooLong = errors.New("description must be ≤ 1000 characters")
	ErrRewardTooLow       = errors.New("reward must be ≥ 1,000,000 ugnot")
	ErrURLTooLong         = errors.New("submission URL must be ≤ 200 characters")
	ErrURLNotHTTPS        = errors.New("submission URL must start with https://")
	ErrTooManyTags        = errors.New("max 5 tags per bounty")
	ErrTagTooLong         = errors.New("tags must be ≤ 16 characters each")
	ErrTagInvalid         = errors.New("tags must match ^[a-z0-9-]+$")
	ErrDeadlineTooShort   = errors.New("deadlines must be 1-365 days")
	ErrDeadlineExpired    = errors.New("deadline has expired")
	ErrInvalidStatus      = errors.New("invalid status transition")
	ErrUnauthorized       = errors.New("unauthorized: caller not actor")
	ErrSelfClaim          = errors.New("poster cannot claim their own bounty")
	ErrNotWorker          = errors.New("only worker can submit")
	ErrMaxRejections      = errors.New("max rejections reached; worker released")
)

// ValidateTitle checks title length.
func ValidateTitle(title string) error {
	if len(title) < 3 || len(title) > 80 {
		return ErrTitleTooShort
	}
	return nil
}

// ValidateDescription checks description length.
func ValidateDescription(desc string) error {
	if len(desc) > 1000 {
		return ErrDescriptionTooLong
	}
	return nil
}

// ValidateReward checks minimum reward.
func ValidateReward(reward int64) error {
	if reward < MinReward {
		return ErrRewardTooLow
	}
	return nil
}

// ValidateURL checks submission URL format and length.
func ValidateURL(url string) error {
	if len(url) > 200 {
		return ErrURLTooLong
	}
	if !strings.HasPrefix(url, "https://") {
		return ErrURLNotHTTPS
	}
	return nil
}

// ValidateTags checks tag count and format.
func ValidateTags(tags []string) error {
	if len(tags) > 5 {
		return ErrTooManyTags
	}
	tagRe := regexp.MustCompile(`^[a-z0-9-]+$`)
	for _, tag := range tags {
		if len(tag) > 16 {
			return ErrTagTooLong
		}
		if !tagRe.MatchString(tag) {
			return ErrTagInvalid
		}
	}
	return nil
}

// ValidateDeadlineDays checks deadline range.
func ValidateDeadlineDays(days int64) error {
	if days < 1 || days > 365 {
		return ErrDeadlineTooShort
	}
	return nil
}

// Sanitize removes/escapes HTML and markdown link injection.
func Sanitize(text string) string {
	text = strings.ReplaceAll(text, "<", "&lt;")
	text = strings.ReplaceAll(text, ">", "&gt;")
	text = strings.ReplaceAll(text, "`", "'")
	re := regexp.MustCompile(`\[([^\]]+)\]\([^\)]+\)`)
	text = re.ReplaceAllString(text, "$1")
	return text
}

// CanClaim checks if a worker can claim a bounty.
func CanClaim(b *Bounty, worker string, now int64) error {
	if b.Status != StatusOpen {
		return ErrInvalidStatus
	}
	if worker == b.Poster {
		return ErrSelfClaim
	}
	if now > b.ClaimDeadline {
		return ErrDeadlineExpired
	}
	return nil
}

// CanSubmit checks if a worker can submit work.
func CanSubmit(b *Bounty, worker string, now int64) error {
	if b.Status != StatusClaimed {
		return ErrInvalidStatus
	}
	if b.Worker != worker {
		return ErrNotWorker
	}
	if now > b.ClaimDeadline {
		return ErrDeadlineExpired
	}
	return nil
}

// CanApprove checks if a poster can approve work.
func CanApprove(b *Bounty, poster string) error {
	if b.Status != StatusSubmitted {
		return ErrInvalidStatus
	}
	if b.Poster != poster {
		return ErrUnauthorized
	}
	return nil
}

// CanReject checks if a poster can reject work.
// It allows the rejection that reaches MaxRejections (that one releases
// the worker); a further rejection is impossible because the bounty is
// no longer Submitted by then.
func CanReject(b *Bounty, poster string) error {
	if b.Status != StatusSubmitted {
		return ErrInvalidStatus
	}
	if b.Poster != poster {
		return ErrUnauthorized
	}
	if b.RejectionCount >= MaxRejections {
		return ErrMaxRejections
	}
	return nil
}

// CanCancel checks if a poster can cancel a bounty.
func CanCancel(b *Bounty, poster string) error {
	if b.Status != StatusOpen {
		return ErrInvalidStatus
	}
	if b.Poster != poster {
		return ErrUnauthorized
	}
	return nil
}

// CanExpire reports whether a bounty is past a deadline that ends it:
// an Open bounty past its claim deadline, a Claimed bounty whose worker
// missed the claim (work) deadline, or a Submitted bounty past its
// review deadline (poster never decided).
func CanExpire(b *Bounty, now int64) bool {
	switch b.Status {
	case StatusOpen, StatusClaimed:
		return now > b.ClaimDeadline
	case StatusSubmitted:
		return now > b.ReviewDeadline
	default:
		return false
	}
}

// TransitionClaim marks a bounty as claimed.
func TransitionClaim(b *Bounty, worker string, now int64) error {
	if err := CanClaim(b, worker, now); err != nil {
		return err
	}
	b.Status = StatusClaimed
	b.Worker = worker
	b.FirstClaimedAt = now
	return nil
}

// TransitionSubmit marks a bounty as submitted.
func TransitionSubmit(b *Bounty, worker, submissionURL, note string, now int64) error {
	if err := CanSubmit(b, worker, now); err != nil {
		return err
	}
	if err := ValidateURL(submissionURL); err != nil {
		return err
	}
	b.Status = StatusSubmitted
	b.SubmissionURL = Sanitize(submissionURL)
	b.SubmissionNote = Sanitize(note)
	return nil
}

// TransitionApprove marks a bounty as paid.
func TransitionApprove(b *Bounty, poster string) error {
	if err := CanApprove(b, poster); err != nil {
		return err
	}
	b.Status = StatusPaid
	return nil
}

// TransitionReject rejects a submission.
// 1st rejection: back to Claimed, worker retries, reason is recorded.
// 2nd (max) rejection: worker is released and the bounty re-opens.
func TransitionReject(b *Bounty, poster, reason string) error {
	if err := CanReject(b, poster); err != nil {
		return err
	}
	b.RejectionCount++
	b.RejectionReason = Sanitize(reason)
	b.SubmissionURL = ""
	b.SubmissionNote = ""
	if b.RejectionCount >= MaxRejections {
		b.Status = StatusOpen
		b.Worker = ""
		b.FirstClaimedAt = 0
		return nil
	}
	b.Status = StatusClaimed
	return nil
}

// TransitionCancel marks a bounty as cancelled.
func TransitionCancel(b *Bounty, poster string) error {
	if err := CanCancel(b, poster); err != nil {
		return err
	}
	b.Status = StatusCancelled
	return nil
}

// TransitionExpire marks an overdue bounty as expired. Only Open,
// Claimed, and Submitted bounties can expire; terminal states cannot.
func TransitionExpire(b *Bounty, now int64) error {
	if !CanExpire(b, now) {
		return ErrInvalidStatus
	}
	b.Status = StatusExpired
	b.Worker = ""
	b.FirstClaimedAt = 0
	b.SubmissionURL = ""
	b.SubmissionNote = ""
	return nil
}
