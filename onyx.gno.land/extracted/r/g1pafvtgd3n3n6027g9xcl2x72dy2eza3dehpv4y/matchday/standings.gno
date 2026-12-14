package matchday

import (
	"sort"

	"gno.land/p/nt/avl/v0"
)

// ranked is a leaderboard row. it is a copy, never a pointer into state.
type ranked struct {
	rank    int
	addr    address
	name    string
	seq     int
	points  int
	exact   int
	correct int
	picks   int
	settled int
}

type byStanding []ranked

func (s byStanding) Len() int      { return len(s) }
func (s byStanding) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byStanding) Less(i, j int) bool {
	a, b := s[i], s[j]
	if a.points != b.points {
		return a.points > b.points
	}
	if a.exact != b.exact {
		return a.exact > b.exact
	}
	return a.seq < b.seq
}

// standings returns every player, best first. players level on points and
// exact scores share a rank; join order only decides who is listed first.
func standings() []ranked {
	rows := make([]ranked, 0, players.Size())
	players.Iterate("", "", func(_ string, v any) bool {
		p := v.(*player)
		rows = append(rows, ranked{
			addr:    p.addr,
			name:    p.name,
			seq:     p.seq,
			points:  p.points,
			exact:   p.exact,
			correct: p.correct,
			picks:   p.picks.Size(),
			settled: p.settled,
		})
		return false
	})
	sort.Sort(byStanding(rows))
	for i := range rows {
		if i > 0 && rows[i].points == rows[i-1].points && rows[i].exact == rows[i-1].exact {
			rows[i].rank = rows[i-1].rank
		} else {
			rows[i].rank = i + 1
		}
	}
	return rows
}

func rankOf(addr address) int {
	for _, r := range standings() {
		if r.addr == addr {
			return r.rank
		}
	}
	return 0
}

// matchView is a read-only copy of a match for rendering.
type matchView struct {
	id        string
	week      int
	home      string
	away      string
	kickoff   int64
	status    matchStatus
	homeGoals int
	awayGoals int
	picks     int
	homeWins  int
	draws     int
	awayWins  int
}

func viewOf(m *match) matchView {
	return matchView{
		id: m.id, week: m.week, home: m.home, away: m.away, kickoff: m.kickoff,
		status: m.status, homeGoals: m.homeGoals, awayGoals: m.awayGoals,
		picks: m.picks, homeWins: m.homeWins, draws: m.draws, awayWins: m.awayWins,
	}
}

type byKickoff []matchView

func (s byKickoff) Len() int      { return len(s) }
func (s byKickoff) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byKickoff) Less(i, j int) bool {
	if s[i].kickoff != s[j].kickoff {
		return s[i].kickoff < s[j].kickoff
	}
	return s[i].id < s[j].id
}

func weekMatches(week int) []matchView {
	var out []matchView
	v := weekIndex.Get(padWeek(week))
	ok := v != nil
	if !ok {
		return out
	}
	v.(*avl.Tree).Iterate("", "", func(id string, _ any) bool {
		m := matches.Get(id)
		out = append(out, viewOf(m.(*match)))
		return false
	})
	sort.Sort(byKickoff(out))
	return out
}

func weekLabel(week int) string {
	if v := weekLabels.Get(padWeek(week)); v != nil {
		return v.(string)
	}
	return ""
}

// weeks lists the matchweeks that have fixtures, in order.
func weeks() []int {
	var out []int
	weekIndex.Iterate("", "", func(key string, _ any) bool {
		out = append(out, atoiSafe(key))
		return false
	})
	return out
}

type scoreCount struct {
	score string
	count int
}

type byCount []scoreCount

func (s byCount) Len() int      { return len(s) }
func (s byCount) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byCount) Less(i, j int) bool {
	if s[i].count != s[j].count {
		return s[i].count > s[j].count
	}
	return s[i].score < s[j].score
}

// topScorelines returns the most picked scorelines for a match.
func topScorelines(id string, limit int) []scoreCount {
	v := matches.Get(id)
	ok := v != nil
	if !ok {
		return nil
	}
	var out []scoreCount
	v.(*match).scoreline.Iterate("", "", func(k string, c any) bool {
		out = append(out, scoreCount{score: k, count: c.(int)})
		return false
	})
	sort.Sort(byCount(out))
	if len(out) > limit {
		out = out[:limit]
	}
	return out
}

type pickView struct {
	addr   address
	name   string
	home   int
	away   int
	points int
	scored bool
}

func matchPicks(id string) []pickView {
	var out []pickView
	t := picksByID.Get(id)
	ok := t != nil
	if !ok {
		return out
	}
	t.(*avl.Tree).Iterate("", "", func(key string, v any) bool {
		pred := v.(*prediction)
		name := ""
		if p, ok := getPlayer(address(key)); ok {
			name = p.name
		}
		out = append(out, pickView{
			addr: address(key), name: name, home: pred.home, away: pred.away,
			points: pred.points, scored: pred.scored,
		})
		return false
	})
	return out
}

func atoiSafe(s string) int {
	n := 0
	for _, r := range s {
		if r < '0' || r > '9' {
			return 0
		}
		n = n*10 + int(r-'0')
	}
	return n
}
