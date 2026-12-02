package tavernindex

// Project is one registered entry in the index.
type Project struct {
	ID          int
	Name        string
	Category    string // slug, see categories below
	Description string
	Link        string
	Author      address
	Recommends  int
}

type category struct {
	Slug  string
	Label string
}

// Fixed category list. Registration rejects anything outside this list,
// so the index stays browsable instead of fragmenting into free-text tags.
var categories = []category{
	{"bounty-escrow", "Bounty & Escrow"},
	{"games", "Games"},
	{"defi", "DeFi"},
	{"payments", "Payments"},
	{"social", "Social"},
	{"dev-tools", "Dev Tools"},
	{"security", "Security"},
	{"ai-agents", "AI Agents"},
	{"savings", "Savings"},
	{"education", "Education"},
	{"other", "Other"},
}

func categoryLabel(slug string) (string, bool) {
	for _, c := range categories {
		if c.Slug == slug {
			return c.Label, true
		}
	}
	return "", false
}
