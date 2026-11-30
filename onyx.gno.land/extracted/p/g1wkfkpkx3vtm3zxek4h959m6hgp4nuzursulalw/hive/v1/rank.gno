package hive

// Rank is a tavern title earned at MinPercent of a puzzle's max score.
type Rank struct {
	Name       string
	MinPercent int
}

var ranks = []Rank{
	{"Stranger", 0},
	{"Patron", 5},
	{"Regular", 15},
	{"Storyteller", 30},
	{"Bard", 50},
	{"Wordsmith", 70},
	{"Cask Master", 100},
}

// Ranks returns the rank table, lowest first.
func Ranks() []Rank { return append([]Rank(nil), ranks...) }

// RankOf returns the highest rank whose threshold score reaches, given the
// puzzle's max score. A threshold is met at exactly its percentage.
func RankOf(score, max int) Rank {
	best := ranks[0]
	if max <= 0 {
		return best
	}
	for _, r := range ranks {
		if score*100 >= r.MinPercent*max {
			best = r
		}
	}
	return best
}
