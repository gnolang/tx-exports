package rumble

// Points for a match result. Points only ever go up, so they reward
// playing; Elo measures strength.
const (
	PointsWin      = 3
	PointsDraw     = 1
	PointsAncestor = 1 // to the parent of a copied bot, each time the copy wins
)

// Badges, as bits of Entry.Badges.
const (
	BadgeFirstWin    = 1 << iota // won a match
	BadgeDistance                // still moving at the turn limit
	BadgeGiantSlayer             // beat a bot rated 100 or more above it
	BadgeTopThree                // beat a bot in the top 3 of the ladder
	BadgeStreak                  // won 5 matches in a row
	BadgeVeteran                 // won 10 matches
	BadgeAncestor                // a bot copied from it won a match
	badgeCount       = 7
)

var badgeInfo = [badgeCount][2]string{
	{"🏁", "First win"},
	{"🛣️", "Went the distance"},
	{"🗡️", "Giant slayer: beat a bot rated 100+ higher"},
	{"🏆", "Beat a top-3 bot"},
	{"🔥", "Five wins in a row"},
	{"🎖️", "Ten wins"},
	{"🌳", "Ancestor: a copy of this bot won"},
}

func earn(e *Entry, b int) { e.Badges |= b }

// creditAncestor gives a point to the parent of a copied bot when it wins.
func creditAncestor(e *Entry) {
	if e.Parent == "" {
		return
	}
	v := bots.Get(e.Parent)
	if v == nil {
		return
	}
	p := v.(*Entry)
	p.Points += PointsAncestor
	earn(p, BadgeAncestor)
}

// Title returns a rank title for an Elo rating.
func Title(elo int) string {
	switch {
	case elo >= 1450:
		return "Legend"
	case elo >= 1350:
		return "Ace"
	case elo >= 1250:
		return "Racer"
	case elo >= 1150:
		return "Runner"
	}
	return "Spark"
}

// oppRank returns a bot's 1-based place on the ladder.
func oppRank(e *Entry) int {
	r := 1
	bots.Iterate("", "", func(_ string, v any) bool {
		o := v.(*Entry)
		if o.Kind != KindTest && ahead(o, e) {
			r++
		}
		return false
	})
	return r
}

func ahead(a, b *Entry) bool {
	if a.Elo != b.Elo {
		return a.Elo > b.Elo
	}
	if a.Wins != b.Wins {
		return a.Wins > b.Wins
	}
	return a.Name < b.Name
}
