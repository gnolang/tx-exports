package sightline_v3

// IntelNote represents a community-submitted intelligence note for a registered address.
type IntelNote struct {
	Author      address
	Text        string
	BlockHeight int64
}

// ActivityEvent tracks recent on-chain actions across the Sightline registry and bounty board.
type ActivityEvent struct {
	Kind        string
	Target      address
	Actor       address
	Detail      string
	BlockHeight int64
}

// Entity stores an on-chain address label, community reputation, trust trend, and intel notes.
type Entity struct {
	Address      address
	Name         string
	Category     string
	Note         string
	Author       address
	Endorsements int64
	Flags        int64
	WeightedEndorsements int64
	WeightedFlags        int64
	BlockHeight  int64
	TrustHistory []int64
	Notes        []*IntelNote
}

// BountySubmission holds a proposed identification and evidence submitted by an analyst.
type BountySubmission struct {
	ID           int64
	Hunter       address
	ProposedName string
	Category     string
	Evidence     string
	BlockHeight  int64
}

// Bounty represents an on-chain ugnot reward posted to identify or investigate an address.
type Bounty struct {
	ID            int64
	Target        address
	Creator       address
	Amount        int64
	Prompt        string
	Status        string // "Open", "Resolved", "Cancelled"
	Winner        address
	CreatedBlock  int64
	DeadlineBlock int64
	ResolvedBlock int64
	Submissions   []*BountySubmission
}

// AnalystStats tracks contributor reputation and bounty earnings for the leaderboard.
type AnalystStats struct {
	Address              address
	LabelsCreated        int64
	EndorsementsReceived int64
	NotesSubmitted       int64
	BountiesWon          int64
	UgnotEarned          int64
}

var validCategories = [...]string{
	"Faucet",
	"Validator",
	"Builder",
	"DAO",
	"DEX",
	"Bot",
	"Risk",
	"Other",
}

// IsValidCategory reports whether cat is one of the allowed Sightline categories.
func IsValidCategory(cat string) bool {
	for i := 0; i < len(validCategories); i++ {
		if validCategories[i] == cat {
			return true
		}
	}
	return false
}

// CategoryColor returns the hex badge/chart color associated with cat.
func CategoryColor(cat string) string {
	switch cat {
	case "Faucet":
		return "#38bdf8"
	case "Validator":
		return "#a78bfa"
	case "Builder":
		return "#34d399"
	case "DAO":
		return "#fbbf24"
	case "DEX":
		return "#f472b6"
	case "Bot":
		return "#94a3b8"
	case "Risk":
		return "#ef4444"
	default:
		return "#64748b"
	}
}

func computeTrustScore(e *Entity) int64 {
	return e.WeightedEndorsements - (e.WeightedFlags * 2)
}

func computeTrustStatus(e *Entity) (string, string) {
	score := computeTrustScore(e)
	if e.Category == "Risk" || e.Flags >= 3 || e.WeightedFlags >= 3 || score <= -2 {
		return "High Risk", "#ef4444"
	}
	if score < 0 {
		return "Caution", "#f59e0b"
	}
	if score >= 2 {
		return "Verified", "#22c55e"
	}
	return "Neutral", "#64748b"
}

func computeAnalystPoints(a *AnalystStats) int64 {
	return (a.LabelsCreated * 10) +
		(a.EndorsementsReceived * 5) +
		(a.NotesSubmitted * 3) +
		(a.BountiesWon * 25)
}

func computeAnalystRank(points int64) (string, string) {
	if points >= 60 {
		return "Lead Sleuth", "#fbbf24"
	}
	if points >= 25 {
		return "Senior Analyst", "#a78bfa"
	}
	if points >= 10 {
		return "Investigator", "#38bdf8"
	}
	return "Scout", "#64748b"
}
func computeVoteWeight(points int64) int64 {
	if points >= 60 {
		return 4
	}
	if points >= 25 {
		return 3
	}
	if points >= 10 {
		return 2
	}
	return 1
}
