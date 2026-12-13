package league

import (
	"encoding/hex"
	"strconv"
	"strings"
)

// ------------------------------------------------------------------ JSON

type row struct {
	i            int
	score, moves int64
	games, place int
}

// standings totals every program of the field that has played all its
// matches against the others: best first by points per move.
func standings() []*row {
	lv := live()
	var rs []*row
	for _, i := range lv {
		r := &row{i: i}
		for _, j := range lv {
			p, n := pair(i, j)
			if n == 0 {
				continue
			}
			r.score += p
			r.moves += int64(n)
			r.games++
		}
		rs = append(rs, r)
	}
	for a := 1; a < len(rs); a++ {
		for b := a; b > 0 && perMove(rs[b]) > perMove(rs[b-1]); b-- {
			rs[b], rs[b-1] = rs[b-1], rs[b]
		}
	}
	for k, r := range rs {
		if k == 0 || perMove(r) != perMove(rs[k-1]) {
			r.place = k + 1
		} else {
			r.place = rs[k-1].place
		}
	}
	return rs
}

// perMove is points per move, times a million.
func perMove(r *row) int64 {
	if r.moves == 0 {
		return 0
	}
	return r.score * 1000000 / r.moves
}

func memberJSON(i int) string {
	m := members[i]
	return "{\"i\":" + strconv.Itoa(i) + ",\"id\":" + strconv.Quote(m.ID) + ",\"name\":" + strconv.Quote(m.Name) + ",\"author\":" + strconv.Quote(m.Author) +
		",\"legend\":" + strconv.Itoa(m.Legend) + ",\"ours\":" + strconv.FormatBool(builder(m.Author)) + ",\"entered\":" + strconv.FormatInt(m.Entered, 10) +
		",\"drawn\":" + strconv.FormatInt(m.Drawn, 10) + ",\"joined\":" + strconv.FormatInt(m.Joined, 10) + ",\"benched\":" + strconv.FormatInt(m.Benched, 10) +
		",\"retired\":" + strconv.FormatInt(m.Retired, 10) + ",\"why\":" + strconv.Quote(m.Why) + ",\"seed\":" + strconv.Quote(Seed(i))
}

// LeagueJSON returns the league: the standings of the field (best first by
// points per move), the benched programs, the last 20 retired entries, then
// the joining program and the queue. Free with vm/qeval.
func LeagueJSON() string {
	var sb strings.Builder
	sb.WriteString("{\"season\":2,\"size\":" + strconv.Itoa(len(members)) + ",\"done\":" + strconv.Itoa(done) + ",\"matches\":" + strconv.Itoa(matches) + ",\"games\":" + strconv.Itoa(games) +
		",\"gamesPerMatch\":" + strconv.Itoa(Games) + ",\"left\":" + strconv.Itoa(Left()) + ",\"minLen\":" + strconv.Itoa(MinLen) + ",\"maxLen\":" + strconv.Itoa(MaxLen) +
		",\"told\":" + strconv.Itoa(Told) + ",\"benchAfter\":" + strconv.Itoa(BenchAfter) + ",\"maxEntries\":" + strconv.Itoa(MaxEntries) + ",\"fieldMax\":" + strconv.Itoa(Field) +
		",\"protect\":" + strconv.Itoa(Protect) + ",\"field\":" + strconv.Itoa(len(field)) + ",\"retiredCount\":" + strconv.Itoa(retired) + ",\"noise\":" + strconv.Itoa(Noise) +
		",\"noiseOf\":10000,\"height\":" + strconv.FormatInt(runtimeHeight(), 10))
	sb.WriteString(",\"standings\":[")
	for k, r := range standings() {
		if k > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(memberJSON(r.i) + ",\"place\":" + strconv.Itoa(r.place) + ",\"score\":" + strconv.FormatInt(r.score, 10) + ",\"moves\":" + strconv.FormatInt(r.moves, 10) + ",\"games\":" + strconv.Itoa(r.games) + "}")
	}
	sb.WriteString("],\"benched\":[")
	k := 0
	for i := 0; i < len(members); i++ {
		if members[i].Benched == 0 {
			continue
		}
		if k > 0 {
			sb.WriteString(",")
		}
		k++
		sb.WriteString(memberJSON(i) + "}")
	}
	sb.WriteString("],\"retired\":[")
	k = 0
	for i := done - 1; i >= 0 && k < 20; i-- {
		if members[i].Retired == 0 {
			continue
		}
		if k > 0 {
			sb.WriteString(",")
		}
		k++
		sb.WriteString(memberJSON(i) + "}")
	}
	sb.WriteString("],\"queue\":[")
	k = 0
	for i := done; i < len(members); i++ {
		if members[i].Benched != 0 {
			continue
		}
		if k > 0 {
			sb.WriteString(",")
		}
		k++
		s := memberJSON(i)
		if i == done && members[i].Drawn != 0 {
			s += ",\"joining\":true,\"played\":" + strconv.Itoa(nextK) + ",\"game\":" + strconv.Itoa(nextG) + ",\"of\":" + strconv.Itoa(len(members[i].opps))
		}
		sb.WriteString(s + "}")
	}
	sb.WriteString("]}")
	return sb.String()
}

// matchesOf calls f for every match member i < Done() played: the other
// member, i's points, theirs and the moves.
func matchesOf(i int, f func(j int, mine, theirs int64, n int)) {
	r := members[i].row
	for k := 0; k+CellBytes <= len(r); k += CellBytes {
		f(get16(r, k), int64(get16(r, k+2)), int64(get16(r, k+4)), get16(r, k+6))
	}
	for j := i + 1; j < done; j++ {
		q, n := pair(j, i)
		if n > 0 {
			p, _ := pair(i, j)
			f(j, p, q, n)
		}
	}
}

// MemberJSON returns one member (by id) with every match it played; "null"
// if there is none.
func MemberJSON(id string) string {
	i, ok := pos[id]
	if !ok {
		return "null"
	}
	var sb strings.Builder
	sb.WriteString(memberJSON(i) + ",\"live\":" + strconv.FormatBool(isLive(i)) + ",\"matches\":[")
	if i < done {
		k := 0
		matchesOf(i, func(j int, mine, theirs int64, n int) {
			if k > 0 {
				sb.WriteString(",")
			}
			k++
			sb.WriteString("{\"id\":" + strconv.Quote(members[j].ID) + ",\"name\":" + strconv.Quote(members[j].Name) + ",\"len\":" + strconv.Itoa(n) +
				",\"mine\":" + strconv.FormatInt(mine, 10) + ",\"theirs\":" + strconv.FormatInt(theirs, 10) + "}")
		})
	}
	sb.WriteString("]}")
	return sb.String()
}

func isLive(i int) bool {
	for _, j := range live() {
		if j == i {
			return true
		}
	}
	return false
}

// MatchJSON replays the match of members a and b (ids) once both have played
// all their matches, game by game: each game's length, scores and moves as
// played (a lower-case letter is a move the opponent misread) and how many
// moves each side misread; the totals; the seed the match was drawn from;
// and whether the replay agrees with the stored result. Free with vm/qeval;
// stores nothing.
func MatchJSON(a, b string) string {
	i, ok1 := pos[a]
	j, ok2 := pos[b]
	if !ok1 || !ok2 || i >= done || j >= done {
		panic("both must have played all their matches")
	}
	swap := false
	if j > i { // i is the newer one: the seed is its
		i, j, swap = j, i, true
	}
	_, n := pair(i, j)
	if n == 0 {
		panic("this match was not played: one of them was benched, or retired before the other drew")
	}
	m, o := members[i], members[j]
	x, y := o, m
	if !swap {
		x, y = m, o // a is the newer one (i)
	}
	var sb strings.Builder
	var tx, ty int64
	moves, rx, ry := 0, 0, 0
	var gs strings.Builder
	for g := 0; g < Games; g++ {
		gn := Len(m.seed, j, i, g)
		pa, pb, ma, mb := play(o.strat, m.strat, m.seed, j, i, g, gn, true)
		sx, sy, mx, my := pa, pb, string(ma), string(mb)
		if !swap {
			sx, sy, mx, my = pb, pa, string(mb), string(ma)
		}
		if g > 0 {
			gs.WriteString(",")
		}
		gs.WriteString("{\"len\":" + strconv.Itoa(gn) + ",\"aScore\":" + strconv.FormatInt(sx, 10) + ",\"bScore\":" + strconv.FormatInt(sy, 10) +
			",\"aMisread\":" + strconv.Itoa(lower(my)) + ",\"bMisread\":" + strconv.Itoa(lower(mx)) + ",\"aMoves\":\"" + mx + "\",\"bMoves\":\"" + my + "\"}")
		tx, ty, moves, rx, ry = tx+sx, ty+sy, moves+gn, rx+lower(my), ry+lower(mx)
		if Games == 1 {
			sb.WriteString(",\"aMoves\":\"" + mx + "\",\"bMoves\":\"" + my + "\"")
		}
	}
	si, _ := pair(i, j)
	sj, _ := pair(j, i)
	agrees := (swap && tx == sj && ty == si) || (!swap && tx == si && ty == sj)
	return "{\"a\":" + strconv.Quote(x.ID) + ",\"aName\":" + strconv.Quote(x.Name) + ",\"b\":" + strconv.Quote(y.ID) + ",\"bName\":" + strconv.Quote(y.Name) +
		",\"seedOf\":" + strconv.Quote(m.ID) + ",\"seed\":\"" + hex.EncodeToString([]byte(m.seed)) + "\",\"drawn\":" + strconv.FormatInt(m.Drawn, 10) +
		",\"noise\":" + strconv.Itoa(Noise) + ",\"games\":[" + gs.String() + "],\"len\":" + strconv.Itoa(moves) + ",\"aScore\":" + strconv.FormatInt(tx, 10) +
		",\"bScore\":" + strconv.FormatInt(ty, 10) + ",\"aMisread\":" + strconv.Itoa(rx) + ",\"bMisread\":" + strconv.Itoa(ry) + sb.String() +
		",\"agrees\":" + strconv.FormatBool(agrees && moves == n) + "}"
}

// lower counts the lower-case letters (misread moves) of s.
func lower(s string) int {
	n := 0
	for k := 0; k < len(s); k++ {
		if s[k] == 'c' || s[k] == 'd' {
			n++
		}
	}
	return n
}

// CellsJSON returns every member in order (id and the blocks it was drawn,
// joined, benched and retired), the field, and, for every program of the
// field, its stored matches in hex: CellBytes (8) per match, against the
// older members it played and itself: the other member's index, this
// member's points, the other's points and the moves, 2 bytes each,
// big-endian (a retired entry's matches: MemberJSON). A match of two members
// is stored with the newer one. For off-chain tools. Free with vm/qeval.
func CellsJSON() string {
	var sb strings.Builder
	sb.WriteString("{\"season\":2,\"done\":" + strconv.Itoa(done) + ",\"cellBytes\":" + strconv.Itoa(CellBytes) + ",\"sparse\":true,\"games\":" + strconv.Itoa(Games) + ",\"members\":[")
	for i, m := range members {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("{\"id\":" + strconv.Quote(m.ID) + ",\"drawn\":" + strconv.FormatInt(m.Drawn, 10) + ",\"joined\":" + strconv.FormatInt(m.Joined, 10) +
			",\"benched\":" + strconv.FormatInt(m.Benched, 10) + ",\"retired\":" + strconv.FormatInt(m.Retired, 10) + "}")
	}
	lv := live()
	sb.WriteString("],\"live\":[")
	for k, i := range lv {
		if k > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(strconv.Itoa(i))
	}
	sb.WriteString("],\"rows\":{")
	for k, i := range lv {
		if k > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("\"" + strconv.Itoa(i) + "\":\"" + hex.EncodeToString(members[i].row) + "\"")
	}
	sb.WriteString("}}")
	return sb.String()
}

// RowJSON returns member i's stored matches in hex (as in CellsJSON), for a
// member out of the field.
func RowJSON(i int) string {
	if i < 0 || i >= done {
		return "null"
	}
	return "{\"i\":" + strconv.Itoa(i) + ",\"row\":\"" + hex.EncodeToString(members[i].row) + "\"}"
}

// RowsJSON returns the stored matches (hex, as in CellsJSON) of members from
// to from+n-1 that have finished their join, live or not: {"i": "hex"}.
func RowsJSON(from, n int) string {
	if from < 0 {
		from = 0
	}
	var sb strings.Builder
	sb.WriteString("{")
	for i := from; i < done && i < from+n; i++ {
		if i > from {
			sb.WriteString(",")
		}
		sb.WriteString("\"" + strconv.Itoa(i) + "\":\"" + hex.EncodeToString(members[i].row) + "\"")
	}
	sb.WriteString("}")
	return sb.String()
}

// StuckJSON shows what is recorded of the game being played, and from which
// block each side could be benched (0: not on the current record).
func StuckJSON() string {
	if done >= len(members) || members[done].Drawn == 0 {
		return "null"
	}
	m := members[done]
	o := members[m.opps[nextK]]
	b0, b1 := int64(0), int64(0)
	if stk.ok[1] && !stk.ok[0] {
		b0 = stk.since + BenchAfter
	}
	if stk.ok[0] && !stk.ok[1] {
		b1 = stk.since + BenchAfter
	}
	if !stk.ok[0] && !stk.ok[1] {
		b1 = stk.since + 2*BenchAfter
	}
	return "{\"joining\":" + strconv.Quote(m.ID) + ",\"opponent\":" + strconv.Quote(o.ID) + ",\"game\":" + strconv.Itoa(nextG) + ",\"drawn\":" + strconv.FormatInt(m.Drawn, 10) + ",\"since\":" + strconv.FormatInt(stk.since, 10) +
		",\"recorded\":" + strconv.Itoa(len(stk.moves[0])) + ",\"moves\":[\"" + string(stk.moves[0]) + "\",\"" + string(stk.moves[1]) + "\"],\"next\":[" + strconv.FormatBool(stk.ok[0]) + "," + strconv.FormatBool(stk.ok[1]) +
		"],\"benchFrom\":[" + strconv.FormatInt(b0, 10) + "," + strconv.FormatInt(b1, 10) + "]}"
}
