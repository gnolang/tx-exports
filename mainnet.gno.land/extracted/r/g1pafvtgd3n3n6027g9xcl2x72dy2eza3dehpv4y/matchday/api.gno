package matchday

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// renderAPI returns json for the frontend. paths:
//
//	api/summary          realm info, counts and the list of weeks
//	api/week/N           fixtures for a week with crowd numbers
//	api/match/ID         one match; individual picks only after kickoff
//	api/leaderboard      every player, ranked
//	api/player/ADDR      one player and all their picks
func renderAPI(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "" || path == "summary":
		return apiSummary()
	case parts[0] == "week" && len(parts) == 2:
		return apiWeek(atoiSafe(parts[1]))
	case parts[0] == "match" && len(parts) == 2:
		return apiMatch(parts[1])
	case path == "leaderboard":
		return apiLeaderboard()
	case parts[0] == "player" && len(parts) == 2:
		return apiPlayer(parts[1])
	}
	return `{"error":"not found"}`
}

func apiSummary() string {
	var b strings.Builder
	b.WriteString("{")
	b.WriteString(`"realm":` + q(realmPath) + ",")
	b.WriteString(`"admin":` + q(admin.String()) + ",")
	b.WriteString(`"now":` + i64(time.Now().Unix()) + ",")
	b.WriteString(`"currentWeek":` + strconv.Itoa(currentWeek) + ",")
	b.WriteString(`"matches":` + strconv.Itoa(matches.Size()) + ",")
	b.WriteString(`"players":` + strconv.Itoa(players.Size()) + ",")
	b.WriteString(`"picks":` + strconv.Itoa(totalPicks) + ",")
	b.WriteString(`"scoring":{"exact":3,"result":1},`)
	b.WriteString(`"weeks":[`)
	for i, w := range weeks() {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"week":` + strconv.Itoa(w) + `,"label":` + q(weekLabel(w)) +
			`,"matches":` + strconv.Itoa(len(weekMatches(w))) + "}")
	}
	b.WriteString("]}")
	return b.String()
}

func apiWeek(week int) string {
	var b strings.Builder
	b.WriteString(`{"week":` + strconv.Itoa(week) + `,"label":` + q(weekLabel(week)) + `,"now":` +
		i64(time.Now().Unix()) + `,"matches":[`)
	for i, m := range weekMatches(week) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(matchJSON(m))
	}
	b.WriteString("]}")
	return b.String()
}

func apiMatch(id string) string {
	v := matches.Get(normalizeID(id))
	ok := v != nil
	if !ok {
		return `{"error":"not found"}`
	}
	m := viewOf(v.(*match))
	var b strings.Builder
	b.WriteString(`{"match":` + matchJSON(m) + `,"picks":[`)
	if time.Now().Unix() >= m.kickoff || m.status != statusScheduled {
		for i, p := range matchPicks(m.id) {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(`{"address":` + q(p.addr.String()) + `,"name":` + q(p.name) +
				`,"home":` + strconv.Itoa(p.home) + `,"away":` + strconv.Itoa(p.away) +
				`,"points":` + strconv.Itoa(p.points) + `,"scored":` + boolJSON(p.scored) + "}")
		}
	}
	b.WriteString("]}")
	return b.String()
}

func apiLeaderboard() string {
	var b strings.Builder
	b.WriteString(`{"players":[`)
	for i, r := range standings() {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(rankedJSON(r))
	}
	b.WriteString("]}")
	return b.String()
}

func apiPlayer(addrStr string) string {
	addr := address(addrStr)
	p, ok := getPlayer(addr)
	if !ok {
		return `{"error":"not found"}`
	}
	r := ranked{
		rank: rankOf(addr), addr: p.addr, name: p.name, points: p.points, exact: p.exact,
		correct: p.correct, picks: p.picks.Size(), settled: p.settled,
	}
	var b strings.Builder
	b.WriteString(`{"player":` + rankedJSON(r) + `,"picks":[`)
	first := true
	p.picks.Iterate("", "", func(id string, _ any) bool {
		t := picksByID.Get(id)
		ok := t != nil
		if !ok {
			return false
		}
		v := t.(*avl.Tree).Get(addr.String())
		if v == nil {
			return false
		}
		pred := v.(*prediction)
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(`{"matchId":` + idNum(id) + `,"home":` + strconv.Itoa(pred.home) + `,"away":` +
			strconv.Itoa(pred.away) + `,"points":` + strconv.Itoa(pred.points) + `,"scored":` + boolJSON(pred.scored) + "}")
		return false
	})
	b.WriteString("]}")
	return b.String()
}

func matchJSON(m matchView) string {
	var b strings.Builder
	b.WriteString(`{"id":` + idNum(m.id) + `,"week":` + strconv.Itoa(m.week) + `,"home":` + q(m.home) +
		`,"away":` + q(m.away) + `,"kickoff":` + i64(m.kickoff) + `,"status":` + q(m.status.String()))
	if m.status == statusFinal {
		b.WriteString(`,"homeGoals":` + strconv.Itoa(m.homeGoals) + `,"awayGoals":` + strconv.Itoa(m.awayGoals))
	}
	b.WriteString(`,"picks":` + strconv.Itoa(m.picks) + `,"crowd":{"home":` + strconv.Itoa(m.homeWins) +
		`,"draw":` + strconv.Itoa(m.draws) + `,"away":` + strconv.Itoa(m.awayWins) + `},"top":[`)
	for i, s := range topScorelines(m.id, 3) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"score":` + q(s.score) + `,"count":` + strconv.Itoa(s.count) + "}")
	}
	b.WriteString("]}")
	return b.String()
}

func rankedJSON(r ranked) string {
	return `{"rank":` + strconv.Itoa(r.rank) + `,"address":` + q(r.addr.String()) + `,"name":` + q(r.name) +
		`,"points":` + strconv.Itoa(r.points) + `,"exact":` + strconv.Itoa(r.exact) + `,"correct":` +
		strconv.Itoa(r.correct) + `,"picks":` + strconv.Itoa(r.picks) + `,"settled":` + strconv.Itoa(r.settled) + "}"
}

func q(s string) string  { return strconv.Quote(s) }
func i64(n int64) string { return strconv.FormatInt(n, 10) }
func boolJSON(v bool) string {
	if v {
		return "true"
	}
	return "false"
}
