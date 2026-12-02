package sightline

// IntelNote represents a community-submitted intelligence note for a registered address.
type IntelNote struct {
	Author      address
	Text        string
	BlockHeight int64
}

// ActivityEvent tracks recent on-chain actions across the Sightline registry.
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
	BlockHeight  int64
	TrustHistory []int64
	Notes        []*IntelNote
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
	return e.Endorsements - (e.Flags * 2)
}

func computeTrustStatus(e *Entity) (string, string) {
	score := computeTrustScore(e)
	if e.Category == "Risk" || e.Flags >= 3 || score <= -2 {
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