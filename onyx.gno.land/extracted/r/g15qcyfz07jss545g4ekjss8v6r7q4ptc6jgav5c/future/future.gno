// Package future is the open round of the Arena of Realms with an unknown end.
//
// The second realm plays every pair for exactly 200 moves, so a program that
// counts moves can betray on the last ones and never be paid back (Stein and
// Rapoport, a 1980 program, defects on the last two). Axelrod's own second
// tournament (1980) ended each match at a random move for that reason; he
// called what keeps players cooperating "the shadow of the future". This realm plays the same field as the second
// realm (the 15 programs of 1980 and every entrant that has finished its arena
// challenge), with each match ending at a move between MinLen and MaxLen that
// is drawn from the round's seed, after the field is closed. The moves come
// from the second realm's Match function (200 moves, the programs cannot tell
// a round of this realm from any other match); only the first Len moves count.
package future

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/second"
)

const (
	// AdminAddr may set a program aside during a round if it cannot be played.
	AdminAddr = "g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c"
	// MinLen and MaxLen bound a match's length; every length between them is
	// equally likely. A program sees only the moves so far, never the length.
	MinLen = 100
	MaxLen = 199
)

// member is one program in a round's field.
type member struct {
	ID     string // package path, or "1980/<slug>" for a program of 1980
	Name   string
	Author string // g1 address of the entrant, "" for a program of 1980
	Score  int64  // points over the counted moves, set when the round is done
	Moves  int64  // counted moves those points came from
	Games  int    // matches (self-play counts once)
	Out    bool   // set aside by the admin: could not be played
	Place  int
}

// Round is one round robin of the open field, one match per pair, self-play
// included, each ending at its own unknown move.
type Round struct {
	N           int
	Seed        uint64
	StartHeight int64
	DoneHeight  int64
	Next, Total int // matches played, matches in the round
	Done        bool
	field       []*member
	pay         [][]int64 // pay[i][j]: points i earned against j; nil once a later round starts
}

var rounds []*Round

// openField reads the second realm's field: the 15 programs of 1980 and every
// entrant, with whether it has finished its arena challenge.
func openField() []*member {
	var out []*member
	for _, obj := range splitObjects(second.FieldJSON()) {
		if !strings.Contains(obj, "\"ready\":true") {
			continue
		}
		out = append(out, &member{ID: str(obj, "id"), Name: str(obj, "name"), Author: str(obj, "author")})
	}
	return out
}

// Waiting returns how many ready programs have not played a round of this
// realm yet.
func Waiting() int {
	n := 0
	for _, m := range openField() {
		if !played(m.ID) {
			n++
		}
	}
	return n
}

func played(id string) bool {
	if len(rounds) == 0 {
		return false
	}
	return index(rounds[len(rounds)-1], id) >= 0
}

// Start opens round n+1 with every ready program of the open field. Anyone
// may call it when the last round is done and a ready program has not played
// yet. The seed, and with it every match's length, comes from the block that
// starts the round, after the field is closed. Returns the number of matches.
func Start(cur realm) int {
	if len(rounds) > 0 && !rounds[len(rounds)-1].Done {
		panic("round " + strconv.Itoa(len(rounds)) + " is still being played: call Step")
	}
	if Waiting() == 0 {
		panic("no new entrant since the last round")
	}
	h := runtime.ChainHeight()
	r := &Round{N: len(rounds) + 1, StartHeight: h}
	r.Seed = fnv(strconv.FormatInt(h, 10) + "/" + strconv.FormatInt(time.Now().UnixNano(), 10) + "/future/" + strconv.Itoa(r.N))
	r.field = openField()
	n := len(r.field)
	r.Total = n * (n + 1) / 2
	r.pay = make([][]int64, n)
	for i := range r.pay {
		r.pay[i] = make([]int64, n)
	}
	if len(rounds) > 0 {
		rounds[len(rounds)-1].pay = nil // keep only the standings of older rounds
	}
	rounds = append(rounds, r)
	return r.Total
}

// Step plays up to max more matches of the current round and returns how many
// remain. Anyone may call it.
func Step(cur realm, max int) int {
	r := current()
	for k := 0; k < max && r.Next < r.Total; k++ {
		i, j := pairAt(r.Next, len(r.field))
		a, b := r.field[i], r.field[j]
		if !a.Out && !b.Out {
			ma, mb := moves(a.ID, b.ID)
			si, sj := score(ma, mb, Len(r.Seed, i, j))
			r.pay[i][j] = si
			if i != j {
				r.pay[j][i] = sj
			}
		}
		r.Next++
	}
	if r.Next == r.Total {
		finish(r)
	}
	return r.Total - r.Next
}

// SetAside removes a program that cannot be played from the current round:
// its matches are not played and not counted. Admin only.
func SetAside(cur realm, id string) {
	prev := cur.Previous()
	if !prev.IsUser() || prev.Address().String() != AdminAddr {
		panic("admin only")
	}
	r := current()
	k := index(r, id)
	if k < 0 {
		panic("not in this round: " + id)
	}
	r.field[k].Out = true
}

func current() *Round {
	if len(rounds) == 0 || rounds[len(rounds)-1].Done {
		panic("no round is being played: call Start")
	}
	return rounds[len(rounds)-1]
}

// Len is the number of counted moves of the match between field members i
// and j (i <= j) in a round with the given seed.
func Len(seed uint64, i, j int) int {
	x := seed ^ uint64(i+1)*0x9e3779b97f4a7c15 ^ uint64(j+1)*0xbf58476d1ce4e5b9 ^ 0x5bd1e995
	x ^= x >> 31
	x *= 0xd6e8feb86659fd93
	x ^= x >> 32
	return MinLen + int(x%uint64(MaxLen-MinLen+1))
}

// moves plays a against b through the second realm's Match (200 moves, the
// seed taken from the two ids) and returns both move strings.
func moves(a, b string) (string, string) {
	js := second.Match(a, b, 0)
	return str(js, "aMoves"), str(js, "bMoves")
}

func score(ma, mb string, n int) (int64, int64) {
	var si, sj int64
	for t := 0; t < n && t < len(ma) && t < len(mb); t++ {
		x, y := pd.C, pd.C
		if ma[t] == 'D' {
			x = pd.D
		}
		if mb[t] == 'D' {
			y = pd.D
		}
		si += int64(pd.Score(x, y))
		sj += int64(pd.Score(y, x))
	}
	return si, sj
}

func finish(r *Round) {
	for i, m := range r.field {
		m.Score, m.Moves, m.Games = 0, 0, 0
		if m.Out {
			continue
		}
		for j, o := range r.field {
			if o.Out {
				continue
			}
			lo, hi := i, j
			if lo > hi {
				lo, hi = hi, lo
			}
			m.Score += r.pay[i][j]
			m.Moves += int64(Len(r.Seed, lo, hi))
			m.Games++
		}
	}
	for _, m := range r.field {
		m.Place = 0
		if m.Out {
			continue
		}
		m.Place = 1
		for _, o := range r.field {
			if !o.Out && perMove(o) > perMove(m) {
				m.Place++
			}
		}
	}
	r.Done = true
	r.DoneHeight = runtime.ChainHeight()
}

// perMove is points per move, times a million.
func perMove(m *member) int64 {
	if m.Moves == 0 {
		return 0
	}
	return m.Score * 1000000 / m.Moves
}

// pairAt maps a match index to the pair (i, j), i <= j, of an n-member field.
func pairAt(k, n int) (int, int) {
	i := 0
	for k >= n-i {
		k -= n - i
		i++
	}
	return i, i + k
}

// ------------------------------------------------------------------ queries

// Match returns the match of a and b in round n as JSON: the second realm's
// 200 moves for the pair, "len" (the counted moves) and both scores over
// them. With round 0 nothing is drawn: all 200 moves count. Free with
// vm/qeval; stores nothing.
func Match(a, b string, round int) string {
	n := 200
	swap := false
	if round > 0 {
		if round > len(rounds) {
			panic("no round " + strconv.Itoa(round))
		}
		r := rounds[round-1]
		i, j := index(r, a), index(r, b)
		if i < 0 || j < 0 {
			panic("both must have played in round " + strconv.Itoa(round))
		}
		if i > j {
			i, j, swap = j, i, true
		}
		n = Len(r.Seed, i, j)
	}
	x, y := a, b
	if swap {
		x, y = b, a
	}
	js := second.Match(x, y, 0)
	mx, my := str(js, "aMoves"), str(js, "bMoves")
	sx, sy := score(mx, my, n)
	nx, ny := str(js, "aName"), str(js, "bName")
	if swap {
		mx, my, sx, sy, nx, ny = my, mx, sy, sx, ny, nx
	}
	return "{\"round\":" + strconv.Itoa(round) + ",\"len\":" + strconv.Itoa(n) + ",\"a\":" + strconv.Quote(a) + ",\"aName\":" + strconv.Quote(nx) + ",\"b\":" + strconv.Quote(b) + ",\"bName\":" + strconv.Quote(ny) +
		",\"aScore\":" + strconv.FormatInt(sx, 10) + ",\"bScore\":" + strconv.FormatInt(sy, 10) + ",\"aMoves\":\"" + mx + "\",\"bMoves\":\"" + my + "\"}"
}

// FieldJSON is the second realm's field: every program that can play.
func FieldJSON() string { return second.FieldJSON() }

// RoundJSON returns round n (0 = the latest) with its standings, best first,
// as JSON; "null" if there is none. "moves" is the number of counted moves
// behind "score".
func RoundJSON(n int) string {
	if n == 0 {
		n = len(rounds)
	}
	if n < 1 || n > len(rounds) {
		return "null"
	}
	r := rounds[n-1]
	var sb strings.Builder
	sb.WriteString("{\"round\":" + strconv.Itoa(r.N) + ",\"rounds\":" + strconv.Itoa(len(rounds)) + ",\"seed\":\"" + strconv.FormatUint(r.Seed, 16) + "\",\"minLen\":" + strconv.Itoa(MinLen) + ",\"maxLen\":" + strconv.Itoa(MaxLen) + ",\"startHeight\":" + strconv.FormatInt(r.StartHeight, 10) +
		",\"doneHeight\":" + strconv.FormatInt(r.DoneHeight, 10) + ",\"played\":" + strconv.Itoa(r.Next) + ",\"total\":" + strconv.Itoa(r.Total) + ",\"done\":" + strconv.FormatBool(r.Done) + ",\"field\":[")
	for k, m := range ranked(r) {
		if k > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("{\"id\":" + strconv.Quote(m.ID) + ",\"name\":" + strconv.Quote(m.Name) + ",\"author\":" + strconv.Quote(m.Author) + ",\"place\":" + strconv.Itoa(m.Place) +
			",\"score\":" + strconv.FormatInt(m.Score, 10) + ",\"moves\":" + strconv.FormatInt(m.Moves, 10) + ",\"games\":" + strconv.Itoa(m.Games) + ",\"out\":" + strconv.FormatBool(m.Out) + "}")
	}
	sb.WriteString("]}")
	return sb.String()
}

// PayJSON returns the points matrix of round n (0 = the latest) as JSON: "ids"
// in field order, "pay" (pay[i][j] is what i earned against j over the counted
// moves) and "len" (len[i][j], the counted moves of that match). Only the
// latest round keeps its matrix.
func PayJSON(n int) string {
	if n == 0 {
		n = len(rounds)
	}
	if n < 1 || n > len(rounds) || rounds[n-1].pay == nil {
		return "null"
	}
	r := rounds[n-1]
	var sb strings.Builder
	sb.WriteString("{\"round\":" + strconv.Itoa(r.N) + ",\"ids\":[")
	for k, m := range r.field {
		if k > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(strconv.Quote(m.ID))
	}
	sb.WriteString("],\"pay\":")
	matrix(&sb, len(r.field), func(i, j int) int64 { return r.pay[i][j] })
	sb.WriteString(",\"len\":")
	matrix(&sb, len(r.field), func(i, j int) int64 {
		if i > j {
			i, j = j, i
		}
		return int64(Len(r.Seed, i, j))
	})
	sb.WriteString("}")
	return sb.String()
}

func matrix(sb *strings.Builder, n int, f func(i, j int) int64) {
	sb.WriteString("[")
	for i := 0; i < n; i++ {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("[")
		for j := 0; j < n; j++ {
			if j > 0 {
				sb.WriteString(",")
			}
			sb.WriteString(strconv.FormatInt(f(i, j), 10))
		}
		sb.WriteString("]")
	}
	sb.WriteString("]")
}

// ranked returns the field best first once the round is done (ties keep
// field order), else in field order.
func ranked(r *Round) []*member {
	out := make([]*member, len(r.field))
	copy(out, r.field)
	if !r.Done {
		return out
	}
	for a := 1; a < len(out); a++ {
		for b := a; b > 0 && less(out[b], out[b-1]); b-- {
			out[b], out[b-1] = out[b-1], out[b]
		}
	}
	return out
}

func less(x, y *member) bool {
	if x.Out != y.Out {
		return !x.Out
	}
	return perMove(x) > perMove(y)
}

// ------------------------------------------------------------------ helpers

func index(r *Round, id string) int {
	for k, m := range r.field {
		if m.ID == id {
			return k
		}
	}
	return -1
}

// splitObjects splits a JSON array of flat objects (no nested braces outside
// strings) into the objects' texts.
func splitObjects(s string) []string {
	var out []string
	depth, start, inStr, esc := 0, -1, false, false
	for i := 0; i < len(s); i++ {
		c := s[i]
		if inStr {
			if esc {
				esc = false
			} else if c == '\\' {
				esc = true
			} else if c == '"' {
				inStr = false
			}
			continue
		}
		switch c {
		case '"':
			inStr = true
		case '{':
			if depth == 0 {
				start = i
			}
			depth++
		case '}':
			depth--
			if depth == 0 && start >= 0 {
				out = append(out, s[start:i+1])
				start = -1
			}
		}
	}
	return out
}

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

func fnv(s string) uint64 {
	h := uint64(14695981039346656037)
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= 1099511628211
	}
	return h
}
