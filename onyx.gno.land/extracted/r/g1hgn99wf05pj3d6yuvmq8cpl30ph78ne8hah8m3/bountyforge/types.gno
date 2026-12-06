package bountyforge

import (
	"strconv"
	"strings"
)

// ArbiterVote records an individual arbiter's signed split ruling on a disputed milestone.
type ArbiterVote struct {
	Arbiter        address
	ContributorBps int64
	Note           string
	VotedAt        int64
}

// Milestone tracks a single funded deliverable slot inside a Bounty.
type Milestone struct {
	Index                  int
	Amount                 int64
	Status                 string
	ProofSHA256            string
	DeliverableURI         string
	SubmittedAt            int64
	SettledAt              int64
	DisputeOpenedBy        address
	DisputeReason          string
	DisputeOpenedAt        int64
	Votes                  []ArbiterVote
	ResolvedContributorBps int64
	ContributorPaid        int64
	SponsorRefunded        int64
	ArbiterFeePaid         int64
}

// Bounty represents a multi-milestone ugnot escrow with M-of-N arbiter dispute resolution.
type Bounty struct {
	ID               uint64
	Title            string
	SpecHash         string
	Sponsor          address
	Contributor      address
	Status           string
	TotalEscrow      int64
	RemainingEscrow  int64
	DeadlineUnix     int64
	Arbiters         []address
	ArbiterThreshold int
	ArbiterFeeBps    int64
	Milestones       []*Milestone
	CreatedAt        int64
	ClaimedAt        int64
	FinalizedAt      int64
}

// IsArbiter returns true if addr is registered on this bounty's arbiter panel.
func (b *Bounty) IsArbiter(addr address) bool {
	for _, a := range b.Arbiters {
		if a == addr {
			return true
		}
	}
	return false
}

// HasVoted returns true if arbiter already voted on this milestone dispute.
func (m *Milestone) HasVoted(arbiter address) bool {
	for _, v := range m.Votes {
		if v.Arbiter == arbiter {
			return true
		}
	}
	return false
}

// ProofEntry records an indexed SHA-256 deliverable proof submission.
type ProofEntry struct {
	BountyID       uint64
	MilestoneIdx   int
	Contributor    address
	ProofSHA256    string
	DeliverableURI string
	SubmittedAt    int64
}

// ToJSON serializes an ArbiterVote to JSON.
func (v ArbiterVote) ToJSON() string {
	var sb strings.Builder
	sb.WriteString(`{"arbiter":"`)
	sb.WriteString(string(v.Arbiter))
	sb.WriteString(`","contributorBps":`)
	sb.WriteString(strconv.FormatInt(v.ContributorBps, 10))
	sb.WriteString(`,"note":"`)
	writeJSONEscaped(&sb, v.Note)
	sb.WriteString(`","votedAt":`)
	sb.WriteString(strconv.FormatInt(v.VotedAt, 10))
	sb.WriteByte('}')
	return sb.String()
}

// ToJSON serializes a Milestone to JSON.
func (m *Milestone) ToJSON() string {
	var sb strings.Builder
	sb.WriteString(`{"index":`)
	sb.WriteString(strconv.Itoa(m.Index))
	sb.WriteString(`,"amount":`)
	sb.WriteString(strconv.FormatInt(m.Amount, 10))
	sb.WriteString(`,"status":"`)
	sb.WriteString(m.Status)
	sb.WriteString(`","proofSHA256":"`)
	writeJSONEscaped(&sb, m.ProofSHA256)
	sb.WriteString(`","deliverableURI":"`)
	writeJSONEscaped(&sb, m.DeliverableURI)
	sb.WriteString(`","submittedAt":`)
	sb.WriteString(strconv.FormatInt(m.SubmittedAt, 10))
	sb.WriteString(`,"settledAt":`)
	sb.WriteString(strconv.FormatInt(m.SettledAt, 10))
	sb.WriteString(`,"disputeOpenedBy":"`)
	sb.WriteString(string(m.DisputeOpenedBy))
	sb.WriteString(`","disputeReason":"`)
	writeJSONEscaped(&sb, m.DisputeReason)
	sb.WriteString(`","disputeOpenedAt":`)
	sb.WriteString(strconv.FormatInt(m.DisputeOpenedAt, 10))
	sb.WriteString(`,"resolvedContributorBps":`)
	sb.WriteString(strconv.FormatInt(m.ResolvedContributorBps, 10))
	sb.WriteString(`,"contributorPaid":`)
	sb.WriteString(strconv.FormatInt(m.ContributorPaid, 10))
	sb.WriteString(`,"sponsorRefunded":`)
	sb.WriteString(strconv.FormatInt(m.SponsorRefunded, 10))
	sb.WriteString(`,"arbiterFeePaid":`)
	sb.WriteString(strconv.FormatInt(m.ArbiterFeePaid, 10))
	sb.WriteString(`,"votes":[`)
	for i, v := range m.Votes {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(v.ToJSON())
	}
	sb.WriteString(`]}`)
	return sb.String()
}

// ToJSON serializes a Bounty (including all milestones & votes) to JSON.
func (b *Bounty) ToJSON(nowUnix int64) string {
	expired := nowUnix >= b.DeadlineUnix
	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatUint(b.ID, 10))
	sb.WriteString(`,"title":"`)
	writeJSONEscaped(&sb, b.Title)
	sb.WriteString(`","specHash":"`)
	writeJSONEscaped(&sb, b.SpecHash)
	sb.WriteString(`","sponsor":"`)
	sb.WriteString(string(b.Sponsor))
	sb.WriteString(`","contributor":"`)
	sb.WriteString(string(b.Contributor))
	sb.WriteString(`","status":"`)
	sb.WriteString(b.Status)
	sb.WriteString(`","totalEscrow":`)
	sb.WriteString(strconv.FormatInt(b.TotalEscrow, 10))
	sb.WriteString(`,"remainingEscrow":`)
	sb.WriteString(strconv.FormatInt(b.RemainingEscrow, 10))
	sb.WriteString(`,"deadlineUnix":`)
	sb.WriteString(strconv.FormatInt(b.DeadlineUnix, 10))
	sb.WriteString(`,"deadlinePassed":`)
	sb.WriteString(strconv.FormatBool(expired))
	sb.WriteString(`,"arbiterThreshold":`)
	sb.WriteString(strconv.Itoa(b.ArbiterThreshold))
	sb.WriteString(`,"arbiterFeeBps":`)
	sb.WriteString(strconv.FormatInt(b.ArbiterFeeBps, 10))
	sb.WriteString(`,"createdAt":`)
	sb.WriteString(strconv.FormatInt(b.CreatedAt, 10))
	sb.WriteString(`,"claimedAt":`)
	sb.WriteString(strconv.FormatInt(b.ClaimedAt, 10))
	sb.WriteString(`,"finalizedAt":`)
	sb.WriteString(strconv.FormatInt(b.FinalizedAt, 10))
	sb.WriteString(`,"arbiters":[`)
	for i, a := range b.Arbiters {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteByte('"')
		sb.WriteString(string(a))
		sb.WriteByte('"')
	}
	sb.WriteString(`],"milestones":[`)
	for i, m := range b.Milestones {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(m.ToJSON())
	}
	sb.WriteString(`]}`)
	return sb.String()
}

// ToJSON serializes a ProofEntry to JSON.
func (p *ProofEntry) ToJSON() string {
	var sb strings.Builder
	sb.WriteString(`{"found":true,"bountyId":`)
	sb.WriteString(strconv.FormatUint(p.BountyID, 10))
	sb.WriteString(`,"milestoneIdx":`)
	sb.WriteString(strconv.Itoa(p.MilestoneIdx))
	sb.WriteString(`,"contributor":"`)
	sb.WriteString(string(p.Contributor))
	sb.WriteString(`","proofSHA256":"`)
	writeJSONEscaped(&sb, p.ProofSHA256)
	sb.WriteString(`","deliverableURI":"`)
	writeJSONEscaped(&sb, p.DeliverableURI)
	sb.WriteString(`","submittedAt":`)
	sb.WriteString(strconv.FormatInt(p.SubmittedAt, 10))
	sb.WriteByte('}')
	return sb.String()
}

// writeJSONEscaped safely escapes arbitrary UTF-8 strings for JSON string literals.
func writeJSONEscaped(sb *strings.Builder, s string) {
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			sb.WriteString(`\"`)
		case '\\':
			sb.WriteString(`\\`)
		case '\n':
			sb.WriteString(`\n`)
		case '\r':
			sb.WriteString(`\r`)
		case '\t':
			sb.WriteString(`\t`)
		default:
			if c < 0x20 {
				sb.WriteString(`\u00`)
				const hex = "0123456789abcdef"
				sb.WriteByte(hex[c>>4])
				sb.WriteByte(hex[c&0x0f])
			} else {
				sb.WriteByte(c)
			}
		}
	}
}
