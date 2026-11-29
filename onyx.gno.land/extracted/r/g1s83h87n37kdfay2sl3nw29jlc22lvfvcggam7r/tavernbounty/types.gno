package tavernbounty

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

const (
	DenomUGNOT            = "ugnot"
	MicrosPerGNOT   int64 = 1_000_000
	MaxMilestones         = 8
	MaxTitleLen           = 120
	MaxSummaryLen         = 1200
	MaxNoteLen            = 500
	MinTimeoutHours int64 = 1
	MaxTimeoutHours int64 = 24 * 90 // 90 days
)

type QuestStatus string

const (
	StatusOpen      QuestStatus = "OPEN"
	StatusActive    QuestStatus = "ACTIVE"
	StatusCompleted QuestStatus = "COMPLETED"
	StatusCancelled QuestStatus = "CANCELLED"
)

type MilestoneStatus string

const (
	MilestonePending   MilestoneStatus = "PENDING"
	MilestoneSubmitted MilestoneStatus = "SUBMITTED"
	MilestoneApproved  MilestoneStatus = "APPROVED"
	MilestoneDisputed  MilestoneStatus = "DISPUTED"
)

type GuildRank string

const (
	RankApprentice  GuildRank = "Apprentice"
	RankJourneyman  GuildRank = "Journeyman"
	RankMaster      GuildRank = "Master"
	RankGrandmaster GuildRank = "Grandmaster"
)

type Milestone struct {
	Index          int
	Title          string
	Reward         int64 // ugnot
	Status         MilestoneStatus
	DeliverableURL string
	SubmissionNote string
	DisputeReason  string
	ResolutionNote string
	SubmittedAt    time.Time
	ResolvedAt     time.Time
}

type SponsorContribution struct {
	Sponsor address
	Amount  int64 // ugnot
	Note    string
	AddedAt time.Time
}

type Quest struct {
	ID              string
	SeqNum          uint64
	Title           string
	Summary         string
	Category        string
	Patron          address
	Arbiter         address
	Adventurer      address
	Status          QuestStatus
	TotalEscrow     int64 // original + sponsor top-ups (ugnot)
	RemainingEscrow int64 // unpaid ugnot still locked in realm
	PaidOut         int64 // cumulative ugnot released
	ClaimTimeout    time.Duration
	CreatedAt       time.Time
	ClaimedAt       time.Time
	UpdatedAt       time.Time
	Milestones      []*Milestone
	Sponsors        []SponsorContribution
}

type GuildProfile struct {
	Address          address
	XP               int64
	QuestsCompleted  int
	MilestonesPaid   int
	QuestsPosted     int
	TotalEarned      int64 // ugnot
	TotalSponsored   int64 // ugnot
	LastActiveAt     time.Time
}

func (p *GuildProfile) Rank() GuildRank {
	switch {
	case p.XP >= 500:
		return RankGrandmaster
	case p.XP >= 200:
		return RankMaster
	case p.XP >= 50:
		return RankJourneyman
	default:
		return RankApprentice
	}
}

func (q *Quest) CompletedMilestones() int {
	n := 0
	for _, m := range q.Milestones {
		if m.Status == MilestoneApproved {
			n++
		}
	}
	return n
}

func (q *Quest) Deadline() time.Time {
	if q.ClaimedAt.IsZero() {
		return time.Time{}
	}
	return q.ClaimedAt.Add(q.ClaimTimeout)
}

func formatGNOT(ugnot int64) string {
	neg := ""
	v := ugnot
	if v < 0 {
		neg = "-"
		v = -v
	}
	whole := v / MicrosPerGNOT
	frac := v % MicrosPerGNOT
	if frac == 0 {
		return ufmt.Sprintf("%s%d GNOT", neg, whole)
	}
	// Format 2-6 significant decimal places without trailing zeros.
	fracStr := ufmt.Sprintf("%06d", frac)
	fracStr = strings.TrimRight(fracStr, "0")
	return ufmt.Sprintf("%s%d.%s GNOT", neg, whole, fracStr)
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func parseMilestones(spec string) ([]*Milestone, int64) {
	trimmed := strings.TrimSpace(spec)
	if trimmed == "" {
		panic("milestoneSpecs cannot be empty (format: \"Title:ugnot;Title2:ugnot\")")
	}
	parts := strings.Split(trimmed, ";")
	if len(parts) > MaxMilestones {
		panic(ufmt.Sprintf("too many milestones: max %d", MaxMilestones))
	}
	milestones := make([]*Milestone, 0, len(parts))
	var sum int64
	for i, raw := range parts {
		item := strings.TrimSpace(raw)
		if item == "" {
			continue
		}
		colonIdx := strings.LastIndex(item, ":")
		if colonIdx <= 0 || colonIdx >= len(item)-1 {
			panic(ufmt.Sprintf("invalid milestone #%d format: expected \"Title:ugnotAmount\"", i))
		}
		mTitle := strings.TrimSpace(item[:colonIdx])
		amtStr := strings.TrimSpace(item[colonIdx+1:])
		if mTitle == "" || len(mTitle) > MaxTitleLen {
			panic(ufmt.Sprintf("invalid milestone #%d title length", i))
		}
		amt, err := strconv.ParseInt(amtStr, 10, 64)
		if err != nil || amt <= 0 {
			panic(ufmt.Sprintf("milestone #%d reward must be a positive integer ugnot amount", i))
		}
		if sum > (1<<63-1)-amt {
			panic("milestone sum overflow")
		}
		sum += amt
		milestones = append(milestones, &Milestone{
			Index:  len(milestones),
			Title:  mTitle,
			Reward: amt,
			Status: MilestonePending,
		})
	}
	if len(milestones) == 0 {
		panic("at least one milestone is required")
	}
	return milestones, sum
}

func jsonEscape(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(" ")
			} else {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}
