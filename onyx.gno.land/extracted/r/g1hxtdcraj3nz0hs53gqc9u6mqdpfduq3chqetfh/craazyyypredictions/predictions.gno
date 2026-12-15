// Package craazyyypredictions is an on-chain football prediction league:
// fans pick 1X2 + exact score before kickoff lock, an admin settles the
// result, and points land on a public leaderboard. Points only, no staking.
package craazyyypredictions

type Match struct {
	ID        int
	Home      string
	Away      string
	Kickoff   string
	Locked    bool
	Settled   bool
	HomeGoals int
	AwayGoals int
}

type Pick struct {
	Player    string
	MatchID   int
	Outcome   string // "1", "X", or "2"
	HomeGoals int
	AwayGoals int
}

var (
	admin   string
	matches []Match
	picks   []Pick
	points  = map[string]int{}
	players []string
)

// ClaimAdmin lets the first caller become admin (match creator / settler).
func ClaimAdmin(cur realm) string {
	if admin != "" {
		panic("admin already claimed")
	}
	admin = string(cur.Previous().Address())
	return admin
}

func requireAdmin(cur realm) {
	if admin == "" || string(cur.Previous().Address()) != admin {
		panic("only admin")
	}
}

// CreateMatch adds a fixture. Admin only.
func CreateMatch(cur realm, home, away, kickoff string) int {
	requireAdmin(cur)
	if home == "" || away == "" {
		panic("teams required")
	}
	id := len(matches) + 1
	matches = append(matches, Match{ID: id, Home: home, Away: away, Kickoff: kickoff})
	return id
}

// LockMatch closes picks at kickoff. Admin only.
func LockMatch(cur realm, matchID int) {
	requireAdmin(cur)
	m := findMatch(matchID)
	if m.Settled {
		panic("already settled")
	}
	m.Locked = true
}

func findMatch(matchID int) *Match {
	for i := range matches {
		if matches[i].ID == matchID {
			return &matches[i]
		}
	}
	panic("match not found")
}

// PlacePick records one pick per player per match, before lock.
func PlacePick(cur realm, matchID int, outcome string, homeGoals, awayGoals int) {
	m := findMatch(matchID)
	if m.Locked || m.Settled {
		panic("picks closed")
	}
	if outcome != "1" && outcome != "X" && outcome != "2" {
		panic("outcome must be 1, X, or 2")
	}
	if homeGoals < 0 || awayGoals < 0 {
		panic("goals cannot be negative")
	}
	player := string(cur.Previous().Address())
	for _, p := range picks {
		if p.Player == player && p.MatchID == matchID {
			panic("already picked this match")
		}
	}
	picks = append(picks, Pick{Player: player, MatchID: matchID, Outcome: outcome, HomeGoals: homeGoals, AwayGoals: awayGoals})
	if _, ok := points[player]; !ok {
		points[player] = 0
		players = append(players, player)
	}
}

// SettleMatch enters the final score and awards points:
// 3 for correct 1X2, +2 bonus for exact score. Admin only, once.
func SettleMatch(cur realm, matchID, homeGoals, awayGoals int) {
	requireAdmin(cur)
	m := findMatch(matchID)
	if m.Settled {
		panic("already settled")
	}
	if homeGoals < 0 || awayGoals < 0 {
		panic("goals cannot be negative")
	}
	m.Locked = true
	m.Settled = true
	m.HomeGoals = homeGoals
	m.AwayGoals = awayGoals
	result := "X"
	if homeGoals > awayGoals {
		result = "1"
	} else if awayGoals > homeGoals {
		result = "2"
	}
	for _, p := range picks {
		if p.MatchID != matchID {
			continue
		}
		if p.Outcome == result {
			points[p.Player] += 3
		}
		if p.HomeGoals == homeGoals && p.AwayGoals == awayGoals {
			points[p.Player] += 2
		}
	}
}

// PointsOf returns a player's total points.
func PointsOf(player string) int { return points[player] }

// MatchCount returns how many fixtures exist.
func MatchCount() int { return len(matches) }

// Render is the realm's public page: fixtures, results, leaderboard.
func Render(_ string) string {
	b := ""
	b += "# ⚽ Craazyyy Predictions\n\n"
	b += ("Liga prediksi bola on-chain. Tebak 1X2 + skor tepat sebelum kickoff. Benar 1X2 = **3 poin**, skor tepat = **+2 bonus**.\n\n")
	b += ("## Pertandingan\n\n")
	if len(matches) == 0 {
		b += ("_Belum ada pertandingan._\n\n")
	} else {
		b += ("| # | Laga | Kickoff | Status | Skor |\n|---|---|---|---|---|\n")
		for _, m := range matches {
			status := "🟢 Picks open"
			score := "-"
			if m.Settled {
				status = "✅ Settled"
				score = itoa(m.HomeGoals) + "-" + itoa(m.AwayGoals)
			} else if m.Locked {
				status = "🔒 Locked"
			}
			b += ("| " + itoa(m.ID) + " | " + m.Home + " vs " + m.Away + " | " + m.Kickoff + " | " + status + " | " + score + " |\n")
		}
		b += ("\n")
	}
	b += ("## 🏆 Leaderboard\n\n")
	if len(players) == 0 {
		b += ("_Belum ada pemain. Jadilah yang pertama!_\n")
	} else {
		sorted := make([]string, len(players))
		copy(sorted, players)
		for i := 0; i < len(sorted); i++ {
			for j := i + 1; j < len(sorted); j++ {
				if points[sorted[j]] > points[sorted[i]] {
					sorted[i], sorted[j] = sorted[j], sorted[i]
				}
			}
		}
		b += ("| Rank | Pemain | Poin |\n|---|---|---|\n")
		for i, p := range sorted {
			b += ("| " + itoa(i+1) + " | " + p + " | " + itoa(points[p]) + " |\n")
		}
	}
	return b
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	out := ""
	for n > 0 {
		out = string(rune('0'+n%10)) + out
		n /= 10
	}
	if neg {
		out = "-" + out
	}
	return out
}
