// Package openleague is the open league of the Arena of Realms.
//
// A round robin played in one go makes every entrant wait for the next round,
// and its cost grows with the square of the field. Here a program plays the
// moment it joins: one match against every program already in the league and
// one against itself, so the league is always a complete round robin of
// everyone who has joined, and each new program costs one match per member.
//
// As in the future realm (and in Axelrod's second tournament of 1980), each
// match ends at a move between MinLen and MaxLen that no program can see:
// the length is drawn from the seed of the block where the newer program of the
// pair joins, after it was entered. The moves come from the second realm's
// Match function (200 moves, seeded from the two package paths); only the
// first Len moves count, and places go by points per counted move.
//
// The league starts from round 1 of the future realm: Import copies that
// round's 325 points and lengths, played on chain, so they are not paid for
// twice. Every later program joins through Play, which anyone may call.
package openleague

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/future"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/second"
)

const (
	// AdminAddr may import the future realm's round once and set aside a
	// program that cannot be played.
	AdminAddr = "g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c"
	MinLen    = future.MinLen
	MaxLen    = future.MaxLen
)

// prog is one program of the league, in the order it joined.
type prog struct {
	ID     string // package path, or "1980/<slug>" for a program of 1980
	Name   string
	Author string // g1 address of the entrant, "" for a program of 1980
	Height int64  // block it joined at
	Seed   uint64 // drawn at that block; fixes the lengths of its matches with earlier programs
	Out    bool   // set aside by the admin: could not be played
}

var (
	progs    []*prog
	pos      = map[string]int{}
	// cells[i] holds 3 bytes per member j: the points i earned against j over
	// the counted moves (2 bytes) and the counted moves of that match (1 byte).
	// Bytes, not ints, because the chain charges a storage deposit per byte.
	cells    [][]byte
	nextJ    = -1      // while the last program is joining: the next member it plays; -1 when none is
	matches  int       // matches played (imported ones included)
	imported bool
)

// Import starts the league from round 1 of the future realm: its field, in
// that round's order, with that round's points and lengths. Admin only, once.
func Import(cur realm) int {
	assertAdmin(cur)
	if imported || len(progs) > 0 {
		panic("already imported")
	}
	js := future.PayJSON(1)
	if js == "null" {
		panic("the future realm no longer has round 1's matrix")
	}
	r := future.RoundJSON(1)
	h, _ := strconv.ParseInt(num(r, "startHeight"), 10, 64)
	seed, _ := strconv.ParseUint(str(r, "seed"), 16, 64)
	names := fieldNames()
	ids := strList(js[strings.Index(js, "\"ids\":[")+6:])
	pm, lm := intMatrix(js, "pay"), intMatrix(js, "len")
	n := len(ids)
	if len(pm) != n || len(lm) != n {
		panic("bad matrix")
	}
	for i, id := range ids {
		nm := names[id]
		progs = append(progs, &prog{ID: id, Name: nm[0], Author: nm[1], Height: h, Seed: seed})
		pos[id] = i
		cells = append(cells, make([]byte, 3*n))
		for j := 0; j < n; j++ {
			set(i, j, pm[i][j], int(lm[i][j]))
		}
	}
	matches = n * (n + 1) / 2
	imported = true
	return n
}

// Play plays up to max matches of programs joining the league and returns how
// many matches the joining program still has (0: nobody is joining). Anyone
// may call it. A program joins once it has finished its arena challenge and
// entered the second realm's field; it then plays every member that joined
// before it, oldest first, and itself.
func Play(cur realm, max int) int {
	if !imported {
		panic("the league has not started")
	}
	for k := 0; k < max; k++ {
		if nextJ < 0 && !join() {
			return 0
		}
		i := len(progs) - 1
		j := nextJ
		a, b := progs[j], progs[i]
		if !a.Out && !b.Out {
			n := Len(b.Seed, j, i)
			ma, mb := moves(a.ID, b.ID)
			sa, sb := score(ma, mb, n)
			set(j, i, sa, n)
			set(i, j, sb, n)
		}
		matches++
		nextJ++
		if nextJ > i {
			nextJ = -1
		}
	}
	if nextJ < 0 {
		return 0
	}
	return len(progs) - nextJ
}

// join takes the oldest ready program of the second realm's field that is not
// in the league yet, draws its seed from this block, and makes it the joining
// program. It returns false if there is none.
func join() bool {
	for _, obj := range splitObjects(second.FieldJSON()) {
		id := str(obj, "id")
		if _, ok := pos[id]; ok || !strings.Contains(obj, "\"ready\":true") {
			continue
		}
		h := runtime.ChainHeight()
		i := len(progs)
		p := &prog{ID: id, Name: str(obj, "name"), Author: str(obj, "author"), Height: h}
		p.Seed = fnv(strconv.FormatInt(h, 10) + "/" + strconv.FormatInt(time.Now().UnixNano(), 10) + "/league/" + id)
		progs = append(progs, p)
		pos[id] = i
		for r := range cells {
			cells[r] = append(cells[r], 0, 0, 0)
		}
		cells = append(cells, make([]byte, 3*(i+1)))
		nextJ = 0
		return true
	}
	return false
}

// Pending returns how many ready programs have not joined yet, counting one
// that is joining now. Free with vm/qeval.
func Pending() int {
	n := 0
	if nextJ >= 0 {
		n++
	}
	for _, obj := range splitObjects(second.FieldJSON()) {
		if _, ok := pos[str(obj, "id")]; !ok && strings.Contains(obj, "\"ready\":true") {
			n++
		}
	}
	return n
}

// SetAside drops a program that cannot be played: its matches stop counting
// and are not played. Admin only.
func SetAside(cur realm, id string) {
	assertAdmin(cur)
	i, ok := pos[id]
	if !ok {
		panic("not in the league: " + id)
	}
	progs[i].Out = true
}

// pay is what member i earned against j over the counted moves.
func pay(i, j int) int64 { c := cells[i][3*j:]; return int64(c[0])<<8 | int64(c[1]) }

// length is the counted moves of the match of i and j, 0 if not played.
func length(i, j int) int { return int(cells[i][3*j+2]) }

func set(i, j int, p int64, n int) {
	if p < 0 || p > 0xffff || n < 0 || n > 0xff {
		panic("cell out of range")
	}
	c := cells[i][3*j:]
	c[0], c[1], c[2] = byte(p>>8), byte(p), byte(n)
}

func assertAdmin(cur realm) {
	prev := cur.Previous()
	if !prev.IsUser() || prev.Address().String() != AdminAddr {
		panic("admin only")
	}
}

// Len is the number of counted moves of the match between members j <= i,
// drawn from the seed of i, the newer one: the future realm's function.
func Len(seed uint64, j, i int) int { return future.Len(seed, j, i) }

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

// complete is how many members have played all their matches: everyone but
// a program that is joining now.
func complete() int {
	if nextJ >= 0 {
		return len(progs) - 1
	}
	return len(progs)
}

type row struct {
	p            *prog
	score, moves int64
	games, place int
}

// standings totals every member that has played all its matches, best first
// by points per counted move (ties keep join order).
func standings() []*row {
	n := complete()
	rs := make([]*row, 0, n)
	for i := 0; i < n; i++ {
		r := &row{p: progs[i]}
		if !progs[i].Out {
			for j := 0; j < n; j++ {
				if progs[j].Out {
					continue
				}
				r.score += pay(i, j)
				r.moves += int64(length(i, j))
				r.games++
			}
		}
		rs = append(rs, r)
	}
	for a := 1; a < len(rs); a++ {
		for b := a; b > 0 && better(rs[b], rs[b-1]); b-- {
			rs[b], rs[b-1] = rs[b-1], rs[b]
		}
	}
	place := 0
	for k, r := range rs {
		if r.p.Out {
			continue
		}
		if k == 0 || perMove(r) != perMove(rs[k-1]) {
			place = k + 1
		}
		r.place = place
	}
	return rs
}

func better(x, y *row) bool {
	if x.p.Out != y.p.Out {
		return !x.p.Out
	}
	return perMove(x) > perMove(y)
}

// perMove is points per counted move, times a million.
func perMove(r *row) int64 {
	if r.moves == 0 {
		return 0
	}
	return r.score * 1000000 / r.moves
}

// ------------------------------------------------------------------ queries

// Match returns the league match of a and b as JSON: the second realm's 200
// moves for the pair, "len" (the counted moves) and both scores over them.
// Free with vm/qeval; stores nothing.
func Match(a, b string) string {
	i, ok1 := pos[a]
	j, ok2 := pos[b]
	if !ok1 || !ok2 {
		panic("both must be in the league")
	}
	n := length(i, j)
	if n == 0 {
		panic("this match has not been played yet")
	}
	x, y, swap := a, b, false
	if i > j {
		x, y, swap = b, a, true
	}
	js := second.Match(x, y, 0)
	mx, my := str(js, "aMoves"), str(js, "bMoves")
	sx, sy := score(mx, my, n)
	nx, ny := str(js, "aName"), str(js, "bName")
	if swap {
		mx, my, sx, sy, nx, ny = my, mx, sy, sx, ny, nx
	}
	older := progs[i]
	if j > i {
		older = progs[j]
	}
	return "{\"len\":" + strconv.Itoa(n) + ",\"height\":" + strconv.FormatInt(older.Height, 10) + ",\"a\":" + strconv.Quote(a) + ",\"aName\":" + strconv.Quote(nx) + ",\"b\":" + strconv.Quote(b) + ",\"bName\":" + strconv.Quote(ny) +
		",\"aScore\":" + strconv.FormatInt(sx, 10) + ",\"bScore\":" + strconv.FormatInt(sy, 10) + ",\"aMoves\":\"" + mx + "\",\"bMoves\":\"" + my + "\"}"
}

// LeagueJSON returns the standings, best first, as JSON. "moves" is the number
// of counted moves behind "score"; "height" is the block a program joined at.
// A program that is joining now is listed in "joining" with the matches it
// has left, and is not in the standings yet.
func LeagueJSON() string {
	var sb strings.Builder
	sb.WriteString("{\"programs\":" + strconv.Itoa(complete()) + ",\"matches\":" + strconv.Itoa(matches) + ",\"minLen\":" + strconv.Itoa(MinLen) + ",\"maxLen\":" + strconv.Itoa(MaxLen) + ",\"height\":" + strconv.FormatInt(runtime.ChainHeight(), 10))
	if nextJ >= 0 {
		p := progs[len(progs)-1]
		sb.WriteString(",\"joining\":{\"id\":" + strconv.Quote(p.ID) + ",\"name\":" + strconv.Quote(p.Name) + ",\"left\":" + strconv.Itoa(len(progs)-nextJ) + "}")
	}
	sb.WriteString(",\"field\":[")
	for k, r := range standings() {
		if k > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("{\"id\":" + strconv.Quote(r.p.ID) + ",\"name\":" + strconv.Quote(r.p.Name) + ",\"author\":" + strconv.Quote(r.p.Author) + ",\"place\":" + strconv.Itoa(r.place) +
			",\"score\":" + strconv.FormatInt(r.score, 10) + ",\"moves\":" + strconv.FormatInt(r.moves, 10) + ",\"games\":" + strconv.Itoa(r.games) + ",\"height\":" + strconv.FormatInt(r.p.Height, 10) + ",\"out\":" + strconv.FormatBool(r.p.Out) + "}")
	}
	sb.WriteString("]}")
	return sb.String()
}

// PayJSON returns "ids" in join order, "pay" (pay[i][j]: points i earned
// against j over the counted moves) and "len" (counted moves of each match)
// for every member that has played all its matches.
func PayJSON() string {
	n := complete()
	var sb strings.Builder
	sb.WriteString("{\"ids\":[")
	for k := 0; k < n; k++ {
		if k > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(strconv.Quote(progs[k].ID))
	}
	sb.WriteString("],\"pay\":")
	matrix(&sb, n, pay)
	sb.WriteString(",\"len\":")
	matrix(&sb, n, func(i, j int) int64 { return int64(length(i, j)) })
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

// ------------------------------------------------------------------ parsing

// fieldNames maps each id of the second realm's field to its name and author.
func fieldNames() map[string][2]string {
	out := map[string][2]string{}
	for _, obj := range splitObjects(second.FieldJSON()) {
		out[str(obj, "id")] = [2]string{str(obj, "name"), str(obj, "author")}
	}
	return out
}

// num returns the raw number value of "key" in a flat JSON object.
func num(obj, key string) string {
	k := strings.Index(obj, "\""+key+"\":")
	if k < 0 {
		return ""
	}
	i := k + len(key) + 3
	j := i
	for j < len(obj) && (obj[j] == '-' || (obj[j] >= '0' && obj[j] <= '9')) {
		j++
	}
	return obj[i:j]
}

// strList parses a JSON array of strings that starts at s[0] == '['.
func strList(s string) []string {
	var out []string
	for i := 1; i < len(s) && s[i] != ']'; i++ {
		if s[i] != '"' {
			continue
		}
		j := i + 1
		for j < len(s) && s[j] != '"' {
			if s[j] == '\\' {
				j++
			}
			j++
		}
		v, err := strconv.Unquote(s[i : j+1])
		if err != nil {
			panic("bad id list")
		}
		out = append(out, v)
		i = j
	}
	return out
}

// intMatrix parses the array of integer arrays after "key":.
func intMatrix(s, key string) [][]int64 {
	k := strings.Index(s, "\""+key+"\":[[")
	if k < 0 {
		panic("no matrix " + key)
	}
	var out [][]int64
	var row []int64
	i := k + len(key) + 4
	for ; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '[':
			row = nil
		case c == ']':
			if row == nil {
				return out
			}
			out = append(out, row)
			row = nil
			if i+1 < len(s) && s[i+1] == ']' {
				return out
			}
		case c >= '0' && c <= '9':
			j := i
			for j < len(s) && s[j] >= '0' && s[j] <= '9' {
				j++
			}
			v, _ := strconv.ParseInt(s[i:j], 10, 64)
			row = append(row, v)
			i = j - 1
		}
	}
	return out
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
