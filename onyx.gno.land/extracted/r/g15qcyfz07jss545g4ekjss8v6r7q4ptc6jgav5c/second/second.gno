// Package second is the open round of the Arena of Realms: every entrant plays
// every other entrant, and the 15 programs of 1980, on chain.
//
// In 1980 Axelrod ran a second tournament: 62 entrants who had read the
// results of the first. This realm runs rounds the same way. A strategy realm
// enters with Enter (the web app's realms call it together with the arena's
// Enter). Once it has been challenged in the arena, so it is known to finish
// its 80 matches, it plays in the next round. Anyone may Start a round when
// there are new entrants and play it with Step. The seed is fixed by the block
// that starts the round, after the field is closed, so no entrant can choose
// it. Match replays any one match of a round, or plays any two programs
// against each other, as a free read-only query.
package second

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/legends"
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	"gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/arena"
)

const (
	// AdminAddr may set a program aside during a round if it cannot be played.
	AdminAddr = "g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c"
	// Turns is the length of every match.
	Turns = 200
	// LegendPrefix starts the id of a 1980 program, e.g. "1980/tft".
	LegendPrefix = "1980/"
)

// entry is one strategy realm that entered the open round.
type entry struct {
	name, path, author string
	height             int64
	strat              pd.Strategy
}

// member is one program in a round's field.
type member struct {
	ID     string // package path, or "1980/<slug>" for a program of 1980
	Name   string
	Author string // g1 address of the entrant, "" for a program of 1980
	Score  int64  // points, set when the round is done
	Games  int    // matches those points came from (self-play counts once)
	Out    bool   // set aside by the admin: could not be played
	Place  int
	strat  pd.Strategy
}

// Round is one round robin of the open field, one 200-move match per pair,
// self-play included.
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

var (
	entries []*entry
	rounds  []*Round
)

// Enter adds the calling realm's strategy to the open field; one entry per
// realm. Only a realm can call it, from its own crossing function.
func Enter(cur realm, s pd.Strategy) int {
	prev := cur.Previous()
	if prev.IsUser() {
		panic("enter from your strategy realm: call its Enter function")
	}
	pkg := prev.PkgPath()
	if !strings.HasPrefix(pkg, "gno.land/r/") {
		panic("only a realm under gno.land/r/ can enter: " + pkg)
	}
	if s == nil {
		panic("nil strategy")
	}
	if findEntry(pkg) != nil {
		panic("already entered: " + pkg)
	}
	entries = append(entries, &entry{name: clean(s.Name()), path: pkg, author: authorOf(pkg), height: runtime.ChainHeight(), strat: s})
	return len(entries) - 1
}

// ready reports whether e has finished its arena challenge, so its code is
// known to play 80 matches within one transaction.
func ready(e *entry) bool {
	for _, a := range arena.Entrants() {
		if a.Path == e.path {
			return a.Legend == 0 && a.Matches > 0
		}
	}
	return false
}

// Waiting returns how many challenged entrants have not played a round yet.
func Waiting() int {
	n := 0
	for _, e := range entries {
		if ready(e) && !played(e.path) {
			n++
		}
	}
	return n
}

func played(path string) bool {
	if len(rounds) == 0 {
		return false
	}
	for _, m := range rounds[len(rounds)-1].field {
		if m.ID == path {
			return true
		}
	}
	return false
}

// Start opens round n+1 with the 15 programs of 1980 and every challenged
// entrant. Anyone may call it when the last round is done and at least one
// challenged entrant has not played yet. Returns the number of matches.
func Start(cur realm) int {
	if len(rounds) > 0 && !rounds[len(rounds)-1].Done {
		panic("round " + strconv.Itoa(len(rounds)) + " is still being played: call Step")
	}
	if Waiting() == 0 {
		panic("no new entrant since the last round")
	}
	h := runtime.ChainHeight()
	r := &Round{N: len(rounds) + 1, StartHeight: h}
	r.Seed = fnv(strconv.FormatInt(h, 10) + "/" + strconv.FormatInt(time.Now().UnixNano(), 10) + "/" + strconv.Itoa(r.N))
	for k := 0; k < legends.Count; k++ {
		s := legends.Get(k)
		r.field = append(r.field, &member{ID: LegendPrefix + legends.Slug(k), Name: s.Name(), strat: s})
	}
	for _, e := range entries {
		if ready(e) {
			r.field = append(r.field, &member{ID: e.path, Name: e.name, Author: e.author, strat: e.strat})
		}
	}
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
// remain. Anyone may call it. A match takes roughly 10 to 40 million gas.
func Step(cur realm, max int) int {
	r := current()
	for k := 0; k < max && r.Next < r.Total; k++ {
		i, j := pairAt(r.Next, len(r.field))
		a, b := r.field[i], r.field[j]
		if !a.Out && !b.Out {
			si, sj := play(a.strat, b.strat, r.Seed, i, j, nil)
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

// SetAside removes a program that cannot be played (it panics or runs out of
// gas in every Step) from the current round: its matches are not played and
// not counted. Admin only.
func SetAside(cur realm, id string) {
	prev := cur.Previous()
	if !prev.IsUser() || prev.Address().String() != AdminAddr {
		panic("admin only")
	}
	r := current()
	for _, m := range r.field {
		if m.ID == id {
			m.Out = true
			return
		}
	}
	panic("not in this round: " + id)
}

func current() *Round {
	if len(rounds) == 0 || rounds[len(rounds)-1].Done {
		panic("no round is being played: call Start")
	}
	return rounds[len(rounds)-1]
}

func finish(r *Round) {
	for i, m := range r.field {
		m.Score, m.Games = 0, 0
		if m.Out {
			continue
		}
		for j, o := range r.field {
			if !o.Out {
				m.Score += r.pay[i][j]
				m.Games++
			}
		}
	}
	for _, m := range r.field {
		m.Place = 0
		if m.Out {
			continue
		}
		m.Place = 1
		for _, o := range r.field {
			if !o.Out && avgMilli(o) > avgMilli(m) {
				m.Place++
			}
		}
	}
	r.Done = true
	r.DoneHeight = runtime.ChainHeight()
}

func avgMilli(m *member) int64 {
	if m.Games == 0 {
		return 0
	}
	return m.Score * 1000 / int64(m.Games)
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

// play plays one match; member i plays side 0. If rec is not nil it gets both
// move strings.
func play(sa, sb pd.Strategy, seed uint64, i, j int, rec *[2]string) (int64, int64) {
	a := sa.NewPlayer(Turns, mix(seed, i, j, 0))
	b := sb.NewPlayer(Turns, mix(seed, i, j, 1))
	ha := make([]pd.Move, 0, Turns)
	hb := make([]pd.Move, 0, Turns)
	var si, sj int64
	for t := 0; t < Turns; t++ {
		ma := a.Move(ha, hb)
		mb := b.Move(hb, ha)
		if ma != pd.C {
			ma = pd.D
		}
		if mb != pd.C {
			mb = pd.D
		}
		ha = append(ha, ma)
		hb = append(hb, mb)
		si += int64(pd.Score(ma, mb))
		sj += int64(pd.Score(mb, ma))
	}
	if rec != nil {
		rec[0], rec[1] = moves(ha), moves(hb)
	}
	return si, sj
}

func moves(h []pd.Move) string {
	b := make([]byte, len(h))
	for k, m := range h {
		if m == pd.C {
			b[k] = 'C'
		} else {
			b[k] = 'D'
		}
	}
	return string(b)
}

func mix(seed uint64, i, j, side int) uint64 {
	x := seed ^ uint64(i)*0x9e3779b97f4a7c15 ^ uint64(j)*0xbf58476d1ce4e5b9 ^ uint64(side+1)
	x ^= x >> 31
	x *= 0xd6e8feb86659fd93
	x ^= x >> 32
	return x
}

// ------------------------------------------------------------------ queries

// Match plays programs a and b (package paths, or "1980/<slug>") against each
// other for 200 moves and returns the moves and scores as JSON. With round > 0
// it replays their match of that round, with that round's seed; with round 0
// the seed comes from the two ids. Free with vm/qeval; stores nothing.
func Match(a, b string, round int) string {
	sa, na := lookup(a)
	sb, nb := lookup(b)
	var seed uint64
	i, j := 0, 1
	if round > 0 {
		if round > len(rounds) {
			panic("no round " + strconv.Itoa(round))
		}
		r := rounds[round-1]
		i, j = index(r, a), index(r, b)
		if i < 0 || j < 0 {
			panic("both must have played in round " + strconv.Itoa(round))
		}
		seed = r.Seed
		if i > j { // the lower index played side 0 in the round
			var rec [2]string
			sj, si := play(sb, sa, seed, j, i, &rec)
			return matchJSON(a, na, b, nb, si, sj, rec[1], rec[0], round)
		}
	} else {
		seed = fnv(a + "|" + b)
	}
	var rec [2]string
	si, sj := play(sa, sb, seed, i, j, &rec)
	return matchJSON(a, na, b, nb, si, sj, rec[0], rec[1], round)
}

func matchJSON(a, na, b, nb string, sa, sb int64, ma, mb string, round int) string {
	return "{\"round\":" + strconv.Itoa(round) + ",\"a\":" + strconv.Quote(a) + ",\"aName\":" + strconv.Quote(na) + ",\"b\":" + strconv.Quote(b) + ",\"bName\":" + strconv.Quote(nb) +
		",\"aScore\":" + strconv.FormatInt(sa, 10) + ",\"bScore\":" + strconv.FormatInt(sb, 10) + ",\"aMoves\":\"" + ma + "\",\"bMoves\":\"" + mb + "\"}"
}

func lookup(id string) (pd.Strategy, string) {
	if strings.HasPrefix(id, LegendPrefix) {
		for k := 0; k < legends.Count; k++ {
			if LegendPrefix+legends.Slug(k) == id {
				s := legends.Get(k)
				return s, s.Name()
			}
		}
	}
	if e := findEntry(id); e != nil {
		return e.strat, e.name
	}
	panic("not in the open field: " + id)
}

func index(r *Round, id string) int {
	for k, m := range r.field {
		if m.ID == id {
			return k
		}
	}
	return -1
}

// FieldJSON lists every program that can play: the 15 of 1980, then the
// entrants, with whether each is ready (challenged in the arena).
func FieldJSON() string {
	var sb strings.Builder
	sb.WriteString("[")
	for k := 0; k < legends.Count; k++ {
		if k > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("{\"id\":" + strconv.Quote(LegendPrefix+legends.Slug(k)) + ",\"name\":" + strconv.Quote(legends.Get(k).Name()) + ",\"legend\":" + strconv.Itoa(k+1) + ",\"ready\":true}")
	}
	for _, e := range entries {
		sb.WriteString(",{\"id\":" + strconv.Quote(e.path) + ",\"name\":" + strconv.Quote(e.name) + ",\"author\":" + strconv.Quote(e.author) +
			",\"height\":" + strconv.FormatInt(e.height, 10) + ",\"ready\":" + strconv.FormatBool(ready(e)) + "}")
	}
	sb.WriteString("]")
	return sb.String()
}

// RoundJSON returns round n (0 = the latest) with its standings, best first,
// as JSON; "null" if there is none.
func RoundJSON(n int) string {
	if n == 0 {
		n = len(rounds)
	}
	if n < 1 || n > len(rounds) {
		return "null"
	}
	r := rounds[n-1]
	var sb strings.Builder
	sb.WriteString("{\"round\":" + strconv.Itoa(r.N) + ",\"rounds\":" + strconv.Itoa(len(rounds)) + ",\"seed\":\"" + strconv.FormatUint(r.Seed, 16) + "\",\"startHeight\":" + strconv.FormatInt(r.StartHeight, 10) +
		",\"doneHeight\":" + strconv.FormatInt(r.DoneHeight, 10) + ",\"played\":" + strconv.Itoa(r.Next) + ",\"total\":" + strconv.Itoa(r.Total) + ",\"done\":" + strconv.FormatBool(r.Done) + ",\"field\":[")
	for k, m := range ranked(r) {
		if k > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("{\"id\":" + strconv.Quote(m.ID) + ",\"name\":" + strconv.Quote(m.Name) + ",\"author\":" + strconv.Quote(m.Author) + ",\"place\":" + strconv.Itoa(m.Place) +
			",\"score\":" + strconv.FormatInt(m.Score, 10) + ",\"games\":" + strconv.Itoa(m.Games) + ",\"out\":" + strconv.FormatBool(m.Out) + "}")
	}
	sb.WriteString("]}")
	return sb.String()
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
	return avgMilli(x) > avgMilli(y)
}

// PayJSON returns the points matrix of round n (0 = the latest) as JSON:
// "ids" in field order and "pay", where pay[i][j] is what i earned against j
// (0 for a match not played yet). Only the latest round keeps its matrix.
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
	sb.WriteString("],\"pay\":[")
	for i, row := range r.pay {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("[")
		for j, x := range row {
			if j > 0 {
				sb.WriteString(",")
			}
			sb.WriteString(strconv.FormatInt(x, 10))
		}
		sb.WriteString("]")
	}
	sb.WriteString("]}")
	return sb.String()
}

// ------------------------------------------------------------------ helpers

func findEntry(path string) *entry {
	for _, e := range entries {
		if e.path == path {
			return e
		}
	}
	return nil
}

func fnv(s string) uint64 {
	h := uint64(14695981039346656037)
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= 1099511628211
	}
	return h
}

func authorOf(pkg string) string {
	rest := strings.TrimPrefix(pkg, "gno.land/r/")
	if i := strings.IndexByte(rest, '/'); i >= 0 {
		return rest[:i]
	}
	return rest
}

func clean(s string) string {
	var sb strings.Builder
	n := 0
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			r = ' '
		}
		if n >= 48 {
			break
		}
		sb.WriteRune(r)
		n++
	}
	out := strings.TrimSpace(sb.String())
	if out == "" {
		return "Unnamed"
	}
	return out
}

func fmtAvg(total int64, games int) string {
	if games == 0 {
		return "-"
	}
	d := int64(games)
	x := (total*10 + d/2) / d
	return strconv.FormatInt(x/10, 10) + "." + strconv.FormatInt(x%10, 10)
}
