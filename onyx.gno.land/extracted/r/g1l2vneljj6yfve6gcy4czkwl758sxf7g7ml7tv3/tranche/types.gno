package tranche

import (
	"strconv"
	"strings"

	"gno.land/p/g1l2vneljj6yfve6gcy4czkwl758sxf7g7ml7tv3/tranchemath"
)

const (
	StatusActive    = "ACTIVE"
	StatusPaused    = "PAUSED"
	StatusDisputed  = "DISPUTED"
	StatusCompleted = "COMPLETED"
	StatusCancelled = "CANCELLED"
	StatusResolved  = "RESOLVED"

	MilestonePending   = "PENDING"
	MilestoneSubmitted = "PROOF_SUBMITTED"
	MilestoneApproved  = "APPROVED"
	MilestoneCancelled = "CANCELLED"

	MaxTitleLen     = 96
	MaxSummaryLen   = 240
	MaxNoteLen      = 200
	MaxMilestones   = 12
	MaxAuditEntries = 64
	UgnotDenom      = "ugnot"
)

// Milestone represents a discrete deliverable-gated ugnot tranche inside a Grant.
type Milestone struct {
	Title       string
	Amount      int64
	Status      string
	ProofHash   string
	ProofNote   string
	SubmittedAt int64
	ApprovedAt  int64
	ApprovedBy  address
}

// Grant represents a funded hybrid (linear block-height stream + milestone tranches)
// escrow agreement between a Sponsor, Recipient, and optional independent Arbiter.
type Grant struct {
	ID                 uint64
	Title              string
	Summary            string
	Sponsor            address
	Recipient          address
	Arbiter            address
	Schedule           tranchemath.Schedule
	Milestones         []*Milestone
	MilestonesTotal    int64
	MilestonesApproved int64
	Claimed            int64
	Refunded           int64
	Status             string
	CreatedHeight      int64
	ClosedHeight       int64
	Paused             bool
	PausedAt           int64
	PausedBlocks       int64
	DisputeReason      string
	DisputeOpenedBy    address
	RulingNote         string
}

// TotalDeposited returns the total initial ugnot escrow funded for the grant.
func (g *Grant) TotalDeposited() int64 {
	return g.Schedule.StreamAmount + g.MilestonesTotal
}

// LockedBalance returns the remaining ugnot held by the realm for this grant.
func (g *Grant) LockedBalance() int64 {
	rem := g.TotalDeposited() - g.Claimed - g.Refunded
	if rem < 0 {
		return 0
	}
	return rem
}

// EffectivePausedBlocks returns cumulative paused blocks including any active pause.
func (g *Grant) EffectivePausedBlocks(nowHeight int64) int64 {
	pb := g.PausedBlocks
	if g.Paused && nowHeight > g.PausedAt {
		pb += nowHeight - g.PausedAt
	}
	return pb
}

// AuditEntry records an immutable state transition for transparent on-chain auditing.
type AuditEntry struct {
	Height  int64
	GrantID uint64
	Action  string
	Actor   address
	Amount  int64
	Note    string
}

// sanitizeInline removes newlines, control chars, and Markdown table/link breakers
// while bounding length so user input can never corrupt gnoweb rendering.
func sanitizeInline(raw string, maxLen int) string {
	s := strings.TrimSpace(raw)
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '\r' || c == '\n' || c == '\t' {
			b.WriteByte(' ')
			continue
		}
		if c < 32 || c == 127 {
			continue
		}
		// Escape characters that break Markdown tables or inject raw HTML/links.
		switch c {
		case '|', '<', '>', '`', '[', ']':
			continue
		default:
			b.WriteByte(c)
		}
	}
	out := strings.TrimSpace(b.String())
	if maxLen > 0 && len(out) > maxLen {
		out = strings.TrimSpace(out[:maxLen])
	}
	return out
}

func isValidHexSHA256(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < 64; i++ {
		c := s[i]
		isDigit := c >= '0' && c <= '9'
		isLower := c >= 'a' && c <= 'f'
		isUpper := c >= 'A' && c <= 'F'
		if !isDigit && !isLower && !isUpper {
			return false
		}
	}
	return true
}

func escapeJSON(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '\\':
			b.WriteString(`\\`)
		case '"':
			b.WriteString(`\"`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if s[i] >= 32 {
				b.WriteByte(s[i])
			}
		}
	}
	return b.String()
}

func jsonStr(s string) string {
	return `"` + escapeJSON(s) + `"`
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 16 {
		return s
	}
	return s[:10] + "..." + s[len(s)-6:]
}

// parseMilestonesSpec parses "Title1:Amount1;Title2:Amount2" into validated Milestones.
// Empty string yields an empty slice (pure continuous stream grant).
func parseMilestonesSpec(spec string) ([]*Milestone, int64) {
	trimmed := strings.TrimSpace(spec)
	if trimmed == "" {
		return nil, 0
	}
	parts := strings.Split(trimmed, ";")
	if len(parts) > MaxMilestones {
		panic("too many milestones (max 12)")
	}
	var out []*Milestone
	var total int64
	for _, raw := range parts {
		item := strings.TrimSpace(raw)
		if item == "" {
			continue
		}
		sep := strings.LastIndex(item, ":")
		if sep <= 0 || sep >= len(item)-1 {
			panic("invalid milestone format; expected Title:AmountUgnot")
		}
		title := sanitizeInline(item[:sep], MaxTitleLen)
		if title == "" {
			panic("milestone title cannot be empty")
		}
		amt, err := strconv.ParseInt(strings.TrimSpace(item[sep+1:]), 10, 64)
		if err != nil || amt <= 0 {
			panic("milestone amount must be a positive integer ugnot value")
		}
		if total > (1<<62)-amt {
			panic("milestone total overflow")
		}
		total += amt
		out = append(out, &Milestone{
			Title:  title,
			Amount: amt,
			Status: MilestonePending,
		})
	}
	return out, total
}
