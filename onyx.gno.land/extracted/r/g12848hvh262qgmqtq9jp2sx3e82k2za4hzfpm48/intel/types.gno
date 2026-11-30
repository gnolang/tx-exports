package intel

// Entity stores community-curated on-chain intelligence for a target address.
type Entity struct {
	Address      address
	Name         string
	Category     string
	Note         string
	Author       address
	Endorsements int64
	Flags        int64
	BlockHeight  int64
}

var validCategories = [8]string{
	"Faucet",
	"Validator",
	"Builder",
	"DAO",
	"DEX",
	"Bot",
	"Risk",
	"Other",
}

// IsValidCategory reports whether cat is one of the allowed Sightline entity categories.
func IsValidCategory(cat string) bool {
	switch cat {
	case "Faucet", "Validator", "Builder", "DAO", "DEX", "Bot", "Risk", "Other":
		return true
	default:
		return false
	}
}

// CategoryColor returns a distinct high-contrast hex color for each entity category.
func CategoryColor(cat string) string {
	switch cat {
	case "Faucet":
		return "#22d3ee"
	case "Validator":
		return "#34d399"
	case "Builder":
		return "#38bdf8"
	case "DAO":
		return "#a78bfa"
	case "DEX":
		return "#fbbf24"
	case "Bot":
		return "#fb923c"
	case "Risk":
		return "#f87171"
	case "Other":
		return "#94a3b8"
	default:
		return "#64748b"
	}
}
