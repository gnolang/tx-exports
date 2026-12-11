package ecoleague

import (
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/second"
)

// ------------------------------------------------------------------ forecast

// Trial is a program's matches against the league as it stands, played
// without storing anything (see Forecast).
type Trial struct {
	ID, Name string
	Source   string  // "league": entered here; "second": the old open field
	Opp      []int   // member indexes: every member that has played all its matches and was not benched
	Mine     []int64 // points the program earned against Opp[k]
	Theirs   []int64 // points Opp[k] earned against it
	Moves    []int   // moves of that match
	Self     int64   // points of its match against itself (both sides)
	SelfMoves int
}

// Forecast plays the program at path against every member that has played
// all its matches and was not benched, and against itself, and stores
// nothing. Free with vm/qeval. The lengths and player seeds come from
// sha256("forecast|" + path), not from a drawn seed: the real ones are drawn
// only after the program enters, so this is a forecast. The program may be
// an entry of this league (one still waiting, for example) or any program in
// the old open field (the realm .../second), which can be played only while
// every member it meets is a 1980 program or in that field too.
func Forecast(path string) Trial {
	seed := hash("forecast|" + path)
	v := len(members) // the index a new program would get
	t := Trial{ID: path}
	if i, ok := pos[path]; ok {
		m := members[i]
		t.Name, t.Source = m.Name, "league"
		for j := 0; j < done; j++ {
			o := members[j]
			if o.Benched != 0 || j == i {
				continue
			}
			n := Len(seed, j, v)
			a, b, _, _ := play(o.strat, m.strat, seed, j, v, n, false)
			t.Opp = append(t.Opp, j)
			t.Theirs = append(t.Theirs, a)
			t.Mine = append(t.Mine, b)
			t.Moves = append(t.Moves, n)
		}
		n := Len(seed, v, v)
		a, b, _, _ := play(m.strat, m.strat, seed, v, v, n, false)
		_ = a
		t.Self, t.SelfMoves = b, n
		return t
	}
	field := second.FieldJSON()
	if !strings.Contains(field, "\"id\":"+strconv.Quote(path)) {
		panic("not entered here nor in the old open field: " + path)
	}
	t.Source = "second"
	for j := 0; j < done; j++ {
		o := members[j]
		if o.Benched != 0 {
			continue
		}
		if !strings.Contains(field, "\"id\":"+strconv.Quote(o.ID)) {
			panic(o.Name + " (" + o.ID + ") is not in the old open field, so an old entry cannot be played against it here")
		}
		n := Len(seed, j, v)
		js := second.Match(path, o.ID, 0)
		mine, theirs := scoreLetters(str(js, "aMoves"), str(js, "bMoves"), n)
		if t.Name == "" {
			t.Name = str(js, "aName")
		}
		t.Opp = append(t.Opp, j)
		t.Mine = append(t.Mine, mine)
		t.Theirs = append(t.Theirs, theirs)
		t.Moves = append(t.Moves, n)
	}
	n := Len(seed, v, v)
	js := second.Match(path, path, 0)
	mine, _ := scoreLetters(str(js, "aMoves"), str(js, "bMoves"), n)
	t.Self, t.SelfMoves = mine, n
	if t.Name == "" {
		t.Name = str(js, "aName")
	}
	return t
}

func scoreLetters(ma, mb string, n int) (int64, int64) {
	if len(ma) < n || len(mb) < n {
		panic("match too short")
	}
	return scoreOf([]byte(ma[:n]), []byte(mb[:n]))
}

// ------------------------------------------------------------------ JSON

type row struct {
	i            int
	score, moves int64
	games, place int
}

// standings totals every member that has played all its matches and was not
// benched, against every other such member: best first by points per move.
func standings() []*row {
	var rs []*row
	for i := 0; i < done; i++ {
		if members[i].Benched != 0 {
			continue
		}
		r := &row{i: i}
		for j := 0; j < done; j++ {
			if members[j].Benched != 0 {
				continue
			}
			p, n := cell(i, j)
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
	s := "{\"i\":" + strconv.Itoa(i) + ",\"id\":" + strconv.Quote(m.ID) + ",\"name\":" + strconv.Quote(m.Name) + ",\"author\":" + strconv.Quote(m.Author) +
		",\"legend\":" + strconv.Itoa(m.Legend) + ",\"ours\":" + strconv.FormatBool(ours(m)) + ",\"entered\":" + strconv.FormatInt(m.Entered, 10) +
		",\"drawn\":" + strconv.FormatInt(m.Drawn, 10) + ",\"joined\":" + strconv.FormatInt(m.Joined, 10) + ",\"benched\":" + strconv.FormatInt(m.Benched, 10) +
		",\"why\":" + strconv.Quote(m.Why) + ",\"seed\":" + strconv.Quote(Seed(i))
	return s
}

// LeagueJSON returns the league: the standings of every member that has
// played all its matches (best first by points per move), then the joining
// program and the queue. Free with vm/qeval.
func LeagueJSON() string {
	var sb strings.Builder
	sb.WriteString("{\"size\":" + strconv.Itoa(len(members)) + ",\"done\":" + strconv.Itoa(done) + ",\"matches\":" + strconv.Itoa(matches) + ",\"left\":" + strconv.Itoa(Left()) +
		",\"minLen\":" + strconv.Itoa(MinLen) + ",\"maxLen\":" + strconv.Itoa(MaxLen) + ",\"told\":" + strconv.Itoa(Told) + ",\"benchAfter\":" + strconv.Itoa(BenchAfter) +
		",\"maxEntries\":" + strconv.Itoa(MaxEntries) + ",\"height\":" + strconv.FormatInt(runtimeHeight(), 10))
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
			s += ",\"joining\":true,\"played\":" + strconv.Itoa(nextJ) + ",\"of\":" + strconv.Itoa(i+1)
		}
		sb.WriteString(s + "}")
	}
	sb.WriteString("]}")
	return sb.String()
}

// MemberJSON returns one member (by id) with its matches against every
// member that has played all its matches; "null" if there is none.
func MemberJSON(id string) string {
	i, ok := pos[id]
	if !ok {
		return "null"
	}
	var sb strings.Builder
	sb.WriteString(memberJSON(i) + ",\"matches\":[")
	if i < done {
		k := 0
		for j := 0; j < done; j++ {
			p, n := cell(i, j)
			q, _ := cell(j, i)
			if n == 0 {
				continue
			}
			if k > 0 {
				sb.WriteString(",")
			}
			k++
			sb.WriteString("{\"id\":" + strconv.Quote(members[j].ID) + ",\"name\":" + strconv.Quote(members[j].Name) + ",\"len\":" + strconv.Itoa(n) +
				",\"mine\":" + strconv.FormatInt(p, 10) + ",\"theirs\":" + strconv.FormatInt(q, 10) + "}")
		}
	}
	sb.WriteString("]}")
	return sb.String()
}

// MatchJSON replays the match of members a and b (ids) once both have played
// all their matches: the moves, the length, both scores and the seed it was
// drawn from, and whether the replay agrees with the stored scores. Free with
// vm/qeval; stores nothing.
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
	_, n := cell(i, j)
	if n == 0 {
		panic("this match was not played: one of them was benched")
	}
	m, o := members[i], members[j]
	pa, pb, ma, mb := play(o.strat, m.strat, m.seed, j, i, n, true)
	sj, _ := cell(j, i)
	si, _ := cell(i, j)
	agrees := pa == sj && pb == si
	x, y := o, m
	sx, sy, mx, my := pa, pb, string(ma), string(mb)
	if !swap {
		// a is the newer one (i)
		x, y, sx, sy, mx, my = m, o, pb, pa, string(mb), string(ma)
	}
	return "{\"a\":" + strconv.Quote(x.ID) + ",\"aName\":" + strconv.Quote(x.Name) + ",\"b\":" + strconv.Quote(y.ID) + ",\"bName\":" + strconv.Quote(y.Name) +
		",\"len\":" + strconv.Itoa(n) + ",\"seedOf\":" + strconv.Quote(m.ID) + ",\"seed\":\"" + hex.EncodeToString([]byte(m.seed)) + "\",\"drawn\":" + strconv.FormatInt(m.Drawn, 10) +
		",\"aScore\":" + strconv.FormatInt(sx, 10) + ",\"bScore\":" + strconv.FormatInt(sy, 10) + ",\"aMoves\":\"" + mx + "\",\"bMoves\":\"" + my + "\",\"agrees\":" + strconv.FormatBool(agrees) + "}"
}

// CellsJSON returns every member in order (id and the blocks it was drawn,
// joined and benched) and the stored results of every member that has played
// all its matches, in hex: 3 bytes per opponent j (the points earned against
// j, 2 bytes big-endian, then the moves of that match, 0 if not played). For
// off-chain tools: the server's dry run loads the league from it. Free with
// vm/qeval.
func CellsJSON() string {
	var sb strings.Builder
	sb.WriteString("{\"done\":" + strconv.Itoa(done) + ",\"members\":[")
	for i, m := range members {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("{\"id\":" + strconv.Quote(m.ID) + ",\"drawn\":" + strconv.FormatInt(m.Drawn, 10) + ",\"joined\":" + strconv.FormatInt(m.Joined, 10) + ",\"benched\":" + strconv.FormatInt(m.Benched, 10) + "}")
	}
	sb.WriteString("],\"cells\":[")
	for i := 0; i < done; i++ {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("\"" + hex.EncodeToString(cells[i]) + "\"")
	}
	sb.WriteString("]}")
	return sb.String()
}

// StuckJSON shows what is recorded of the match being played, and from which
// block each side could be benched (0: not on the current record).
func StuckJSON() string {
	if done >= len(members) || members[done].Drawn == 0 {
		return "null"
	}
	m, o := members[done], members[nextJ]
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
	return "{\"joining\":" + strconv.Quote(m.ID) + ",\"opponent\":" + strconv.Quote(o.ID) + ",\"drawn\":" + strconv.FormatInt(m.Drawn, 10) + ",\"since\":" + strconv.FormatInt(stk.since, 10) +
		",\"recorded\":" + strconv.Itoa(len(stk.moves[0])) + ",\"moves\":[\"" + string(stk.moves[0]) + "\",\"" + string(stk.moves[1]) + "\"],\"next\":[" + strconv.FormatBool(stk.ok[0]) + "," + strconv.FormatBool(stk.ok[1]) +
		"],\"benchFrom\":[" + strconv.FormatInt(b0, 10) + "," + strconv.FormatInt(b1, 10) + "]}"
}

// ------------------------------------------------------------------ parsing

// str returns the string value of "key" in a flat JSON object, "" if absent.
func str(obj, key string) string {
	k := strings.Index(obj, "\""+key+"\":\"")
	if k < 0 {
		return ""
	}
	i := k + len(key) + 4
	j := i
	for j < len(obj) && obj[j] != '"' {
		if obj[j] == '\\' {
			j++
		}
		j++
	}
	if j >= len(obj) {
		return ""
	}
	v, err := strconv.Unquote(obj[i-1 : j+1])
	if err != nil {
		return obj[i:j]
	}
	return v
}
