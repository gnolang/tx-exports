// Package pact implements a trustless on-chain milestone escrow and team
// revenue-split vault protocol on Gno.land.
package pact

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g1sca7l9jeam7pgd2xz6nc4ptgrtzxlauwxeajlh/splitmath"
)

const (
	MaxMilestones = 12
	MaxTitleLen   = 120
	MaxSummaryLen = 500
	MaxProofLen   = 256
	MaxReasonLen  = 256
	UgnotPerGnot  = int64(1_000_000)
)

// MilestoneStatus tracks the lifecycle of a single funded milestone.
type MilestoneStatus string

const (
	StatusFunded    MilestoneStatus = "FUNDED"
	StatusSubmitted MilestoneStatus = "SUBMITTED"
	StatusReleased  MilestoneStatus = "RELEASED"
	StatusDisputed  MilestoneStatus = "DISPUTED"
	StatusRefunded  MilestoneStatus = "REFUNDED"
)

var (
	ErrUserCallOnly       = errors.New("pact: only direct user calls (maketx call) are accepted")
	ErrPactNotFound       = errors.New("pact: pact not found")
	ErrInvalidTitle       = errors.New("pact: title is required and must be <= 120 chars")
	ErrInvalidSummary     = errors.New("pact: summary must be <= 500 chars")
	ErrInvalidArbiter     = errors.New("pact: arbiter must be a valid address or empty")
	ErrInvalidMilestones  = errors.New("pact: expected 1..12 milestones formatted as 'Title:ugnotAmount'")
	ErrInvalidMilestoneID = errors.New("pact: milestone index out of bounds")
	ErrInsufficientFunds  = errors.New("pact: sent ugnot is less than total milestone funding")
	ErrUnauthorized       = errors.New("pact: caller is not authorized for this action")
	ErrInvalidState       = errors.New("pact: milestone is not in a valid state for this transition")
	ErrNoArbiter          = errors.New("pact: no arbiter configured for dispute resolution")
	ErrDeadlineNotReached = errors.New("pact: pact deadline has not passed yet")
	ErrInvalidProof       = errors.New("pact: proof URL/note is required and must be <= 256 chars")
	ErrInvalidReason      = errors.New("pact: dispute reason is required and must be <= 256 chars")
)

// Milestone represents a single deliverable and its locked ugnot escrow tranche.
type Milestone struct {
	Title       string
	AmountUgnot int64
	Status      MilestoneStatus
	ProofURL    string
	DisputeNote string
	UpdatedAt   int64
}

// Pact represents a multi-milestone, multi-recipient escrow contract.
type Pact struct {
	ID             uint64
	Title          string
	Summary        string
	Client         address
	Arbiter        address
	Recipients     []splitmath.Recipient
	Milestones     []Milestone
	TotalUgnot     int64
	ReleasedUgnot  int64
	RefundedUgnot  int64
	CreatedAt      int64
	DeadlineUnix   int64
	CreatedHeight  int64
}

// RemainingUgnot returns the ugnot currently still locked inside this pact.
func (p *Pact) RemainingUgnot() int64 {
	return p.TotalUgnot - p.ReleasedUgnot - p.RefundedUgnot
}

// IsRecipient checks whether addr is one of the split beneficiaries.
func (p *Pact) IsRecipient(addr address) bool {
	for _, r := range p.Recipients {
		if r.Address == addr {
			return true
		}
	}
	return false
}

// IsSettled returns true when every milestone is either Released or Refunded.
func (p *Pact) IsSettled() bool {
	for _, m := range p.Milestones {
		if m.Status != StatusReleased && m.Status != StatusRefunded {
			return false
		}
	}
	return true
}

// OverallStatus summarizes the pact state for tables and UI badges.
func (p *Pact) OverallStatus() string {
	if p.IsSettled() {
		if p.ReleasedUgnot > 0 && p.RefundedUgnot == 0 {
			return "COMPLETED"
		}
		if p.ReleasedUgnot == 0 && p.RefundedUgnot > 0 {
			return "REFUNDED"
		}
		return "SETTLED"
	}
	for _, m := range p.Milestones {
		if m.Status == StatusDisputed {
			return "DISPUTED"
		}
	}
	for _, m := range p.Milestones {
		if m.Status == StatusSubmitted {
			return "IN_REVIEW"
		}
	}
	return "ACTIVE"
}

// parseMilestones parses "Title 1:3000000,Title 2:7000000" into Milestone structs.
func parseMilestones(spec string, now int64) ([]Milestone, int64, error) {
	spec = strings.TrimSpace(spec)
	if spec == "" {
		return nil, 0, ErrInvalidMilestones
	}
	parts := strings.Split(spec, ",")
	if len(parts) == 0 || len(parts) > MaxMilestones {
		return nil, 0, ErrInvalidMilestones
	}

	milestones := make([]Milestone, 0, len(parts))
	var total int64
	for _, raw := range parts {
		entry := strings.TrimSpace(raw)
		sep := strings.LastIndex(entry, ":")
		if sep <= 0 || sep == len(entry)-1 {
			return nil, 0, ErrInvalidMilestones
		}
		title := strings.TrimSpace(entry[:sep])
		amtStr := strings.TrimSpace(entry[sep+1:])
		if title == "" || len(title) > 80 {
			return nil, 0, ErrInvalidMilestones
		}
		amt, err := strconv.ParseInt(amtStr, 10, 64)
		if err != nil || amt <= 0 {
			return nil, 0, ErrInvalidMilestones
		}
		total += amt
		milestones = append(milestones, Milestone{
			Title:       title,
			AmountUgnot: amt,
			Status:      StatusFunded,
			UpdatedAt:   now,
		})
	}
	return milestones, total, nil
}

// pactKey produces a zero-padded 10-digit AVL key so lexicographical order == numeric order.
func pactKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 10 {
		return s
	}
	return strings.Repeat("0", 10-len(s)) + s
}

// formatGnot formats ugnot into a human-readable GNOT string (e.g. 2500000 -> "2.50 GNOT").
func formatGnot(ugnot int64) string {
	whole := ugnot / UgnotPerGnot
	rem := ugnot % UgnotPerGnot
	if rem < 0 {
		rem = -rem
	}
	if rem == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	// Show up to 4 decimals, trimmed of trailing zeros.
	frac := rem / 100 // 4 decimal digits
	fracStr := strconv.FormatInt(frac, 10)
	if len(fracStr) < 4 {
		fracStr = strings.Repeat("0", 4-len(fracStr)) + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	if fracStr == "" {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}
