package matchday

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// AddMatch adds one fixture to a matchweek. kickoff is unix seconds (utc)
// and must be in the future. It returns the new match id.
func AddMatch(cur realm, week int, home, away string, kickoff int64) string {
	assertAdmin(cur.Previous().Address())
	return addMatch(week, home, away, kickoff)
}

// AddMatches adds several fixtures in one transaction.
// Format: "Home|Away|kickoff;Home|Away|kickoff", kickoff in unix seconds.
// It returns the new ids, comma separated.
func AddMatches(cur realm, week int, fixtures string) string {
	assertAdmin(cur.Previous().Address())
	var ids []string
	for _, row := range strings.Split(fixtures, ";") {
		row = strings.TrimSpace(row)
		if row == "" {
			continue
		}
		parts := strings.Split(row, "|")
		if len(parts) != 3 {
			panic("each fixture needs home|away|kickoff: " + row)
		}
		kickoff, err := strconv.ParseInt(strings.TrimSpace(parts[2]), 10, 64)
		if err != nil {
			panic("bad kickoff in: " + row)
		}
		ids = append(ids, addMatch(week, parts[0], parts[1], kickoff))
	}
	if len(ids) == 0 {
		panic("no fixtures given")
	}
	return strings.Join(ids, ",")
}

// SetResult enters the final score and scores every pick on the match.
// It can be called again to correct a result; points are recomputed.
func SetResult(cur realm, matchID string, home, away int) {
	assertAdmin(cur.Previous().Address())
	m := mustMatch(matchID)
	if m.status == statusVoid {
		panic("this match is void")
	}
	if time.Now().Unix() < m.kickoff {
		panic("the match has not kicked off yet")
	}
	if !validGoals(home) || !validGoals(away) {
		panic("goals must be between 0 and " + strconv.Itoa(maxGoals))
	}
	m.status = statusFinal
	m.homeGoals = home
	m.awayGoals = away

	picksFor(m.id).Iterate("", "", func(key string, v any) bool {
		pred := v.(*prediction)
		p, _ := getPlayer(address(key))
		unscore(p, pred)
		pts := scorePick(pred.home, pred.away, home, away)
		pred.points = pts
		pred.scored = true
		p.points += pts
		p.settled++
		if pts == pointsExact {
			p.exact++
		} else if pts == pointsCorrect {
			p.correct++
		}
		return false
	})
}

// VoidMatch cancels a match (postponed, abandoned). Any points already
// given for it are taken back, and no new picks are accepted.
func VoidMatch(cur realm, matchID string) {
	assertAdmin(cur.Previous().Address())
	m := mustMatch(matchID)
	if m.status == statusVoid {
		return
	}
	m.status = statusVoid
	picksFor(m.id).Iterate("", "", func(key string, v any) bool {
		pred := v.(*prediction)
		p, _ := getPlayer(address(key))
		unscore(p, pred)
		return false
	})
}

// RescheduleMatch moves the kickoff of a match that has not been played.
func RescheduleMatch(cur realm, matchID string, kickoff int64) {
	assertAdmin(cur.Previous().Address())
	m := mustMatch(matchID)
	if m.status != statusScheduled {
		panic("only scheduled matches can move")
	}
	if kickoff <= time.Now().Unix() {
		panic("the new kickoff must be in the future")
	}
	m.kickoff = kickoff
}

// SetCurrentWeek chooses which matchweek the home page shows.
func SetCurrentWeek(cur realm, week int) {
	assertAdmin(cur.Previous().Address())
	if week < 1 {
		panic("weeks start at 1")
	}
	currentWeek = week
}

// SetWeekLabel gives a matchweek a short title, like "dec 19 to 21".
func SetWeekLabel(cur realm, week int, label string) {
	assertAdmin(cur.Previous().Address())
	if week < 1 {
		panic("weeks start at 1")
	}
	label = strings.TrimSpace(label)
	if len(label) > 40 {
		panic("labels are 40 characters at most")
	}
	for _, r := range label {
		if r < 32 || r > 126 || r == '<' || r == '>' || r == '[' || r == ']' {
			panic("labels use plain text only")
		}
	}
	weekLabels.Set(padWeek(week), label)
}

// TransferAdmin hands the admin role to another address.
func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur.Previous().Address())
	if !newAdmin.IsValid() {
		panic("invalid address")
	}
	admin = newAdmin
}

// -- helpers

func assertAdmin(caller address) {
	if caller != admin {
		panic("only the admin can do this")
	}
}

func addMatch(week int, home, away string, kickoff int64) string {
	home = strings.TrimSpace(home)
	away = strings.TrimSpace(away)
	if week < 1 {
		panic("weeks start at 1")
	}
	if !validTeam(home) || !validTeam(away) {
		panic("team names are 2 to 32 plain characters")
	}
	if home == away {
		panic("a team cannot play itself")
	}
	if kickoff <= time.Now().Unix() {
		panic("kickoff must be in the future")
	}
	matchSeq++
	id := padID(matchSeq)
	matches.Set(id, &match{
		id:        id,
		week:      week,
		home:      home,
		away:      away,
		kickoff:   kickoff,
		scoreline: avl.NewTree(),
	})
	weekKey := padWeek(week)
	var ids *avl.Tree
	if v := weekIndex.Get(weekKey); v != nil {
		ids = v.(*avl.Tree)
	} else {
		ids = avl.NewTree()
		weekIndex.Set(weekKey, ids)
	}
	ids.Set(id, true)
	return strconv.Itoa(matchSeq)
}

// unscore takes back whatever a scored prediction gave its player.
func unscore(p *player, pred *prediction) {
	if !pred.scored {
		return
	}
	p.points -= pred.points
	p.settled--
	if pred.points == pointsExact {
		p.exact--
	} else if pred.points == pointsCorrect {
		p.correct--
	}
	pred.points = 0
	pred.scored = false
}
