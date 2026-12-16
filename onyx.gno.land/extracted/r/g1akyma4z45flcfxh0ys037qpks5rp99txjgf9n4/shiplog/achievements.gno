package shiplog

// Achievement is a badge a builder earns on Shiplog. Achievements are worked
// out from on-chain stats, so nobody can grant or fake them.
type Achievement struct {
	ID    string
	Emoji string
	Name  string
	Desc  string
}

var allAchievements = []Achievement{
	{"early", "🌅", "Early Shipper", "One of the first 100 builders on Shiplog"},
	{"first-ship", "⛵", "First Ship", "Posted a first release"},
	{"regular", "📦", "Regular", "Posted 10 releases"},
	{"machine", "🏭", "Shipping Machine", "Posted 50 releases"},
	{"on-a-roll", "🔥", "On a Roll", "Shipped 4 weeks in a row"},
	{"unstoppable", "☄️", "Unstoppable", "Shipped 12 weeks in a row"},
	{"crowd-favorite", "💛", "Crowd Favorite", "Received 100 reactions"},
	{"backed", "🍺", "Backed", "Received a first tip"},
	{"patron", "🤝", "Patron", "Tipped another builder"},
}

// Achievements lists every achievement and how to earn it.
func Achievements() []Achievement {
	out := make([]Achievement, len(allAchievements))
	copy(out, allAchievements)
	return out
}

// AchievementsOf returns the achievements an address has earned.
func AchievementsOf(addr address) []Achievement {
	b, ok := GetBuilder(addr)
	if !ok {
		return nil
	}
	return earned(b)
}

func earned(b Builder) []Achievement {
	var out []Achievement
	for _, a := range allAchievements {
		if hasAchievement(b, a.ID) {
			out = append(out, a)
		}
	}
	return out
}

func hasAchievement(b Builder, id string) bool {
	switch id {
	case "early":
		return b.Joined <= 100
	case "first-ship":
		return b.Shipped >= 1
	case "regular":
		return b.Shipped >= 10
	case "machine":
		return b.Shipped >= 50
	case "on-a-roll":
		return b.BestStreak >= 4
	case "unstoppable":
		return b.BestStreak >= 12
	case "crowd-favorite":
		return b.Reactions >= 100
	case "backed":
		return b.Received > 0
	case "patron":
		return b.Given > 0
	}
	return false
}
