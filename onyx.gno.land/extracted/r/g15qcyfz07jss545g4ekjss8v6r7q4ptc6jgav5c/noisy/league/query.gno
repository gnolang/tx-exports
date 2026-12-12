package league

import (
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
)

// ------------------------------------------------------------------ forecast

// Trial is a program's matches against the league as it stands, played
// without storing anything (see Forecast).
type Trial struct {
	ID, Name  string
	Source    string  // "league": entered here
	Opp       []int   // member indexes: every member that has played all its matches and was not benched
	Mine      []int64 // points the program earned against Opp[k]
	Theirs    []int64 // points Opp[k] earned against it
	Moves     []int   // moves of that match
	Self      int64   // points of its match against itself (both sides)
	SelfMoves int
}

// Forecast plays the entry at path against every member that has played all
// its matches and was not benched, and against itself, Games games each with
// noise, and stores nothing. Free with vm/qeval. The lengths, player seeds and misreads come
// from sha256("forecast|" + path), not from a drawn seed: the real ones are
// drawn only after the program enters, so this is a forecast.
func Forecast(path string) Trial {
	i, ok := pos[path]
	if !ok {
		panic("not entered here: " + path)
	}
	seed := hash("forecast|" + path)
	v := len(members) // the index a new program would get
	m := members[i]
	t := Trial{ID: path, Name: m.Name, Source: "league"}
	for j := 0; j < done; j++ {
		o := members[j]
		if o.Benched != 0 || j == i {
			continue
		}
		a, b, n := match(o.strat, m.strat, seed, j, v)
		t.Opp = append(t.Opp, j)
		t.Theirs = append(t.Theirs, a)
		t.Mine = append(t.Mine, b)
		t.Moves = append(t.Moves, n)
	}
	_, b, n := match(m.strat, m.strat, seed, v, v)
	t.Self, t.SelfMoves = b, n
	return t
}

// match plays all Games games of j (sa) and i (sb) with seed and returns
// j's points, i's points and the moves, summed over the games.
func match(sa, sb pd.Strategy, seed string, j, i int) (int64, int64, int) {
	var pa, pb int64
	moves := 0
	for g := 0; g < Games; g++ {
		n := Len(seed, j, i, g)
		a, b, _, _ := play(sa, sb, seed, j, i, g, n, false)
		pa, pb, moves = pa+a, pb+b, moves+n
	}
	return pa, pb, moves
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
		",\"why\":" + strconv.Quote(m.Why) + ",\"marked\":" + strconv.FormatInt(m.Marked, 10) + ",\"seed\":" + strconv.Quote(Seed(i))
	return s
}

// LeagueJSON returns the league: the standings of every member that has
// played all its matches (best first by points per move), then the joining
// program and the queue. Free with vm/qeval.
func LeagueJSON() string {
	var sb strings.Builder
	sb.WriteString("{\"size\":" + strconv.Itoa(len(members)) + ",\"done\":" + strconv.Itoa(done) + ",\"matches\":" + strconv.Itoa(matches) + ",\"games\":" + strconv.Itoa(games) + ",\"gamesPerMatch\":" + strconv.Itoa(Games) + ",\"left\":" + strconv.Itoa(Left()) +
		",\"minLen\":" + strconv.Itoa(MinLen) + ",\"maxLen\":" + strconv.Itoa(MaxLen) + ",\"told\":" + strconv.Itoa(Told) + ",\"benchAfter\":" + strconv.Itoa(BenchAfter) +
		",\"maxEntries\":" + strconv.Itoa(MaxEntries) + ",\"noise\":" + strconv.Itoa(Noise) + ",\"noiseOf\":10000,\"height\":" + strconv.FormatInt(runtimeHeight(), 10))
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
			s += ",\"joining\":true,\"played\":" + strconv.Itoa(nextJ) + ",\"game\":" + strconv.Itoa(nextG) + ",\"of\":" + strconv.Itoa(i+1)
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
	_, n := cell(i, j)
	if n == 0 {
		panic("this match was not played: one of them was benched")
	}
	m, o := members[i], members[j]
	x, y := o, m
	if !swap {
		x, y = m, o // a is the newer one (i)
	}
	var sb strings.Builder
	var tx, ty int64
	moves, rx, ry := 0, 0, 0
	sb.WriteString("{\"a\":" + strconv.Quote(x.ID) + ",\"aName\":" + strconv.Quote(x.Name) + ",\"b\":" + strconv.Quote(y.ID) + ",\"bName\":" + strconv.Quote(y.Name) +
		",\"seedOf\":" + strconv.Quote(m.ID) + ",\"seed\":\"" + hex.EncodeToString([]byte(m.seed)) + "\",\"drawn\":" + strconv.FormatInt(m.Drawn, 10) +
		",\"noise\":" + strconv.Itoa(Noise) + ",\"games\":[")
	for g := 0; g < Games; g++ {
		gn := Len(m.seed, j, i, g)
		pa, pb, ma, mb := play(o.strat, m.strat, m.seed, j, i, g, gn, true)
		sx, sy, mx, my := pa, pb, string(ma), string(mb)
		if !swap {
			sx, sy, mx, my = pb, pa, string(mb), string(ma)
		}
		if g > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("{\"len\":" + strconv.Itoa(gn) + ",\"aScore\":" + strconv.FormatInt(sx, 10) + ",\"bScore\":" + strconv.FormatInt(sy, 10) +
			",\"aMisread\":" + strconv.Itoa(lower(my)) + ",\"bMisread\":" + strconv.Itoa(lower(mx)) + ",\"aMoves\":\"" + mx + "\",\"bMoves\":\"" + my + "\"}")
		tx, ty, moves, rx, ry = tx+sx, ty+sy, moves+gn, rx+lower(my), ry+lower(mx)
	}
	si, _ := cell(i, j)
	sj, _ := cell(j, i)
	agrees := (swap && tx == sj && ty == si) || (!swap && tx == si && ty == sj)
	sb.WriteString("],\"len\":" + strconv.Itoa(moves) + ",\"aScore\":" + strconv.FormatInt(tx, 10) + ",\"bScore\":" + strconv.FormatInt(ty, 10) +
		",\"aMisread\":" + strconv.Itoa(rx) + ",\"bMisread\":" + strconv.Itoa(ry) + ",\"agrees\":" + strconv.FormatBool(agrees && moves == n) + "}")
	return sb.String()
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
// joined and benched) and the stored results of every member that has played
// all its matches, in hex: CellBytes (4) per opponent j (the points earned
// against j over the Games games of their match, 2 bytes big-endian, then the
// moves of those games, 2 bytes, 0 if not played). For
// off-chain tools: the server's dry run loads the league from it. Free with
// vm/qeval.
func CellsJSON() string {
	var sb strings.Builder
	sb.WriteString("{\"done\":" + strconv.Itoa(done) + ",\"cellBytes\":" + strconv.Itoa(CellBytes) + ",\"games\":" + strconv.Itoa(Games) + ",\"members\":[")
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
	return "{\"joining\":" + strconv.Quote(m.ID) + ",\"opponent\":" + strconv.Quote(o.ID) + ",\"game\":" + strconv.Itoa(nextG) + ",\"drawn\":" + strconv.FormatInt(m.Drawn, 10) + ",\"since\":" + strconv.FormatInt(stk.since, 10) +
		",\"recorded\":" + strconv.Itoa(len(stk.moves[0])) + ",\"moves\":[\"" + string(stk.moves[0]) + "\",\"" + string(stk.moves[1]) + "\"],\"next\":[" + strconv.FormatBool(stk.ok[0]) + "," + strconv.FormatBool(stk.ok[1]) +
		"],\"benchFrom\":[" + strconv.FormatInt(b0, 10) + "," + strconv.FormatInt(b1, 10) + "]}"
}
