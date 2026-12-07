// Package arena replays Axelrod's first computer tournament (1980) between
// strategies that live in other people's realms, and lets anyone find out
// where a new strategy would have placed in it.
//
// Every strategy is a realm that hands the arena a pd.Strategy through a
// crossing call (Enter). The 15 strategies of the 1980 tournament (the
// "legends") are marked by the admin; their round robin (the "classic") is
// played in several transactions with Start and Step. Any other entrant can
// then be challenged once: Challenge plays it against each legend and itself,
// 200 moves x 5 repetitions, with a seed taken from its package path alone,
// and stores where it would have placed as the 16th entrant of 1980.
// Simulate runs the same computation without storing anything, so anyone can
// re-check a result with a free vm/qeval query.
//
// The arena has no anti-cheat code: a strategy's methods run in its own realm,
// and the Gno VM refuses any write from there to the arena's state (the
// histories it is handed, the entries returned by Entrants). A strategy that
// panics or cheats only fails the transaction that plays it.
package arena

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
)

const (
	// ArenaPath is this realm's package path.
	ArenaPath = "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/arena"
	// AdminAddr may mark the legends and start the classic tournament.
	AdminAddr = "g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c"
	// NumLegends is the number of strategies in Axelrod's 1980 tournament.
	NumLegends = 15
	// Turns and Reps are the match length and repetitions of 1980.
	Turns = 200
	Reps  = 5
)

// The published 1980 result (Axelrod, "Effective Choice in the Prisoner's
// Dilemma", J. Conflict Resolution 24(1), Table 2), by place: entrant and
// average score per 200-move match, in tenths.
var (
	paperNames  = [NumLegends]string{"Tit for Tat (Rapoport)", "Tideman and Chieruzzi", "Nydegger", "Grofman", "Shubik", "Stein and Rapoport", "Friedman", "Davis", "Graaskamp", "Downing", "Feld", "Joss", "Tullock", "(Name withheld)", "Random"}
	paperScores = [NumLegends]int64{5045, 5004, 4855, 4819, 4807, 4778, 4734, 4718, 4007, 3906, 3276, 3044, 3005, 2822, 2763}
)

// Entrant is one strategy that entered the arena.
type Entrant struct {
	Name    string // display name, from the strategy
	Path    string // package path of the realm that entered it
	Author  string // the namespace element of Path (the deployer's g1 address)
	Height  int64  // block height of the Enter call
	Legend  int    // 1980 paper place (1-15) for a legend, 0 for a challenger
	Score   int64  // points: over the classic for a legend, over its challenge otherwise
	Matches int    // matches those points came from
	strat   pd.Strategy
	res     *result // challenge result, nil until challenged
}

// result is one challenge: a challenger against every legend and itself.
type result struct {
	row    []int64 // [k]: challenger's points against legend k (paper order); [15]: against itself
	col    []int64 // [k]: legend k's points against the challenger
	moves  string  // repetition 1, bit-packed: per opponent (16), the opponent's moves then the challenger's
	height int64
}

// classic is the round robin between the legends, played by Step.
type classic struct {
	turns, reps int
	seed        uint64
	next        int       // matches played so far
	pay         [][]int64 // pay[i][j]: points legend i (paper order) earned against j
	order       []int     // paper indexes by chain place, set when done
	done        bool
	startHeight int64
	doneHeight  int64
}

var (
	entrants []*Entrant
	legends  [NumLegends]string // legend package paths, by paper place
	cl       *classic
)

// ---------------------------------------------------------------- entering

// Enter adds the calling realm's strategy and returns its entry number. Only a
// realm can call it (from its own crossing function, e.g.
// func Enter(cur realm) int { return arena.Enter(cross(cur), strategy{}) }),
// so an entry is always tied to the code that plays it; one entry per realm.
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
	if find(pkg) != nil {
		panic("already entered: " + pkg)
	}
	e := &Entrant{Name: cleanName(s.Name()), Path: pkg, Author: authorOf(pkg), Height: runtime.ChainHeight(), strat: s}
	for k, p := range legends {
		if p == pkg {
			e.Legend = k + 1
		}
	}
	entrants = append(entrants, e)
	return len(entrants) - 1
}

// SetLegends marks the 15 legend realms, given as their package paths in 1980
// paper order, separated by commas or newlines. Admin only, and only before
// the classic tournament starts. Legends may enter before or after.
func SetLegends(cur realm, paths string) {
	assertAdmin(cur)
	if cl != nil {
		panic("the classic tournament has started; legends are fixed")
	}
	ps := strings.FieldsFunc(paths, func(r rune) bool { return r == ',' || r == '\n' || r == ' ' })
	if len(ps) != NumLegends {
		panic("want " + strconv.Itoa(NumLegends) + " legend paths, got " + strconv.Itoa(len(ps)))
	}
	for _, e := range entrants {
		if e.res != nil {
			for _, p := range ps {
				if p == e.Path {
					panic("already challenged, cannot be a legend: " + p)
				}
			}
		}
	}
	for k, p := range ps {
		legends[k] = p
	}
	for _, e := range entrants {
		e.Legend = 0
		for k, p := range legends {
			if p == e.Path {
				e.Legend = k + 1
			}
		}
	}
}

// Entrants returns the live entries. Other realms get them read-only: the VM
// rejects any write through these pointers from outside the arena.
func Entrants() []*Entrant { return entrants }

// ------------------------------------------------------------------ classic

// Start schedules the classic round robin between the 15 legends (every pair
// once per repetition, self-play included, as in 1980: 120 matches per
// repetition). Admin only; all legends must have entered. Run it with Step.
func Start(cur realm, turns, reps int, seed uint64) {
	assertAdmin(cur)
	ls := legendEntrants()
	if turns <= 0 || reps < 0 {
		panic("bad turns or reps")
	}
	c := &classic{turns: turns, reps: reps, seed: seed, pay: make([][]int64, NumLegends), startHeight: runtime.ChainHeight()}
	for i := range c.pay {
		c.pay[i] = make([]int64, NumLegends)
	}
	for _, e := range ls {
		e.Score, e.Matches = 0, 0
	}
	cl = c
	if reps == 0 {
		finishClassic(c, ls)
	}
}

// Step plays up to max more classic matches and returns how many remain.
// Anyone may call it. 120 matches take about 1.7B gas.
func Step(cur realm, max int) int {
	c := cl
	if c == nil {
		panic("classic tournament not started")
	}
	ls := legendEntrants()
	per := NumLegends * (NumLegends + 1) / 2
	total := per * c.reps
	for k := 0; k < max && c.next < total; k++ {
		rep := c.next / per
		i, j := pairAt(c.next % per)
		si, sj := playMatch(ls[i].strat, ls[j].strat, c.turns, seedFor(c.seed, i, j, rep, 0), seedFor(c.seed, i, j, rep, 1), nil, 0)
		c.pay[i][j] += si
		ls[i].Score += si
		ls[i].Matches++
		if i != j {
			c.pay[j][i] += sj
			ls[j].Score += sj
			ls[j].Matches++
		}
		c.next++
	}
	if c.next == total && !c.done {
		finishClassic(c, ls)
	}
	return total - c.next
}

func finishClassic(c *classic, ls []*Entrant) {
	tot := classicTotals(c)
	order := make([]int, NumLegends)
	for i := range order {
		order[i] = i
	}
	for a := 1; a < len(order); a++ { // insertion sort, ties keep paper order
		for b := a; b > 0 && tot[order[b]] > tot[order[b-1]]; b-- {
			order[b], order[b-1] = order[b-1], order[b]
		}
	}
	c.order = order
	c.done = true
	c.doneHeight = runtime.ChainHeight()
}

// pairAt maps a match index within one repetition to the pair (i, j), i <= j.
func pairAt(k int) (int, int) {
	i := 0
	for k >= NumLegends-i {
		k -= NumLegends - i
		i++
	}
	return i, i + k
}

func classicTotals(c *classic) []int64 {
	tot := make([]int64, NumLegends)
	for i := 0; i < NumLegends; i++ {
		for j := 0; j < NumLegends; j++ {
			tot[i] += c.pay[i][j]
		}
	}
	return tot
}

func classicReady() bool {
	return cl != nil && cl.done && cl.turns == Turns && cl.reps == Reps
}

// ClassicText lists the classic standings, one "name points*1000/matches" line
// per legend, best first.
func ClassicText() string {
	if cl == nil || !cl.done {
		return "classic tournament not finished"
	}
	ls := legendEntrants()
	var sb strings.Builder
	for _, i := range cl.order {
		e := ls[i]
		avg := int64(0)
		if e.Matches > 0 {
			avg = e.Score * 1000 / int64(e.Matches)
		}
		sb.WriteString(e.Name + " " + strconv.FormatInt(avg, 10) + "\n")
	}
	return sb.String()
}

// ---------------------------------------------------------------- challenge

// Challenge plays the entrant at path against each of the 15 legends and
// itself (200 moves x 5 repetitions, seeded from path alone), stores the
// result and returns a one-line summary with the place it would have taken
// in 1980 as the 16th entrant. Anyone may call it; a path is challenged once
// and later calls return the stored result. A strategy that panics or breaks
// the rules fails this transaction only.
func Challenge(cur realm, path string) string {
	e := challenger(path)
	if e.res == nil {
		r := compute(e)
		r.height = runtime.ChainHeight()
		e.res = r
		e.Score = sum(r.row)
		e.Matches = (NumLegends + 1) * Reps
	}
	return summary(e, e.res)
}

// Simulate is Challenge without storing anything: it recomputes the result for
// path from scratch and returns the same summary. Use it with vm/qeval.
func Simulate(path string) string {
	e := challenger(path)
	return summary(e, compute(e))
}

func challenger(path string) *Entrant {
	e := find(path)
	if e == nil {
		panic("not entered: " + path)
	}
	if e.Legend != 0 {
		panic("a legend does not challenge: " + path)
	}
	return e
}

// ChallengeSeed is the seed of path's challenge: FNV-1a (64 bit) of the path.
func ChallengeSeed(path string) uint64 {
	h := uint64(14695981039346656037)
	for i := 0; i < len(path); i++ {
		h ^= uint64(path[i])
		h *= 1099511628211
	}
	return h
}

func compute(e *Entrant) *result {
	ls := legendEntrants()
	seed := ChallengeSeed(e.Path)
	nb := (Turns + 7) / 8
	rec := make([]byte, (NumLegends+1)*2*nb)
	r := &result{row: make([]int64, NumLegends+1), col: make([]int64, NumLegends)}
	for rep := 0; rep < Reps; rep++ {
		for k := 0; k <= NumLegends; k++ {
			var buf []byte
			if rep == 0 {
				buf = rec[k*2*nb : (k+1)*2*nb]
			}
			opp := e.strat
			if k < NumLegends {
				opp = ls[k].strat
			}
			// the legend (or the challenger's twin) plays side 0, the challenger side 1
			so, sc := playMatch(opp, e.strat, Turns, seedFor(seed, k, NumLegends, rep, 0), seedFor(seed, k, NumLegends, rep, 1), buf, nb)
			if k < NumLegends {
				r.row[k] += sc
				r.col[k] += so
			} else {
				r.row[k] += so // self-play counts once, as in the classic
			}
		}
	}
	r.moves = string(rec)
	return r
}

// place returns where a challenger with result r would have finished among
// the 15 legends of 1980 (1-16), and the 16-entrant totals of the legends.
func place(r *result) (int, []int64) {
	tot := classicTotals(cl)
	mine := sum(r.row)
	p := 1
	for k := 0; k < NumLegends; k++ {
		tot[k] += r.col[k]
		if tot[k] > mine {
			p++
		}
	}
	return p, tot
}

func summary(e *Entrant, r *result) string {
	won, tied, lost := 0, 0, 0
	for k := 0; k < NumLegends; k++ {
		switch {
		case r.row[k] > r.col[k]:
			won++
		case r.row[k] == r.col[k]:
			tied++
		default:
			lost++
		}
	}
	s := e.Name + " (" + e.Path + "): "
	if classicReady() {
		p, _ := place(r)
		s += "place " + strconv.Itoa(p) + " of 16 in Axelrod 1980"
	} else {
		s += "place pending (classic tournament not finished)"
	}
	s += ", average " + fmtAvg(sum(r.row), (NumLegends+1)*Reps) + " per match; outscored " + strconv.Itoa(won) + ", tied " + strconv.Itoa(tied) + ", lost to " + strconv.Itoa(lost) + " of 15 legends; fingerprint " + fingerprint(r)
	return s
}

func fingerprint(r *result) string {
	h := uint64(14695981039346656037)
	add := func(s string) {
		for i := 0; i < len(s); i++ {
			h ^= uint64(s[i])
			h *= 1099511628211
		}
	}
	for _, x := range r.row {
		add(strconv.FormatInt(x, 10) + ",")
	}
	for _, x := range r.col {
		add(strconv.FormatInt(x, 10) + ",")
	}
	add(r.moves)
	s := strconv.FormatUint(h, 16)
	for len(s) < 16 {
		s = "0" + s
	}
	return s
}

// ------------------------------------------------------------------ playing

// seedFor derives a per-player seed for one match.
func seedFor(seed uint64, i, j, rep, side int) uint64 {
	x := seed ^ uint64(i)*0x9e3779b97f4a7c15 ^ uint64(j)*0xbf58476d1ce4e5b9 ^ uint64(rep)*0x94d049bb133111eb ^ uint64(side+1)
	x ^= x >> 31
	x *= 0xd6e8feb86659fd93
	x ^= x >> 32
	return x
}

// playMatch plays one match and returns both scores. If rec is not nil it
// receives both move sequences bit-packed (1 = defect): a's in rec[:nb], b's
// in rec[nb:]. A strategy that panics or breaks the realm rules aborts the
// whole transaction: Gno's recover does not catch a panic that crosses a
// realm boundary.
func playMatch(sa, sb pd.Strategy, turns int, seedA, seedB uint64, rec []byte, nb int) (int64, int64) {
	a := sa.NewPlayer(turns, seedA)
	b := sb.NewPlayer(turns, seedB)
	ha := make([]pd.Move, 0, turns)
	hb := make([]pd.Move, 0, turns)
	var si, sj int64
	for t := 0; t < turns; t++ {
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
		if rec != nil {
			if ma == pd.D {
				rec[t/8] |= 1 << uint(t%8)
			}
			if mb == pd.D {
				rec[nb+t/8] |= 1 << uint(t%8)
			}
		}
	}
	return si, sj
}

// Duel plays one match between two entrants (seed 1) and stores nothing.
func Duel(cur realm, a, b string, turns int) string {
	ea, eb := find(a), find(b)
	if ea == nil || eb == nil {
		panic("not entered")
	}
	ia, ib := seedIndex(ea), seedIndex(eb)
	si, sj := playMatch(ea.strat, eb.strat, turns, seedFor(1, ia, ib, 0, 0), seedFor(1, ia, ib, 0, 1), nil, 0)
	return ea.Name + " " + strconv.FormatInt(si, 10) + " - " + strconv.FormatInt(sj, 10) + " " + eb.Name
}

func seedIndex(e *Entrant) int {
	if e.Legend > 0 {
		return e.Legend - 1
	}
	return NumLegends
}

// ------------------------------------------------------------------ helpers

func assertAdmin(cur realm) {
	prev := cur.Previous()
	if !prev.IsUser() || prev.Address().String() != AdminAddr {
		panic("admin only")
	}
}

func find(path string) *Entrant {
	for _, e := range entrants {
		if e.Path == path {
			return e
		}
	}
	return nil
}

// legendEntrants returns the 15 legend entries in paper order.
func legendEntrants() []*Entrant {
	ls := make([]*Entrant, NumLegends)
	for k, p := range legends {
		if p == "" {
			panic("legends not set")
		}
		e := find(p)
		if e == nil {
			panic("legend has not entered: " + p)
		}
		ls[k] = e
	}
	return ls
}

func authorOf(pkg string) string {
	rest := strings.TrimPrefix(pkg, "gno.land/r/")
	if i := strings.IndexByte(rest, '/'); i >= 0 {
		return rest[:i]
	}
	return rest
}

func cleanName(s string) string {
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

func sum(xs []int64) int64 {
	var t int64
	for _, x := range xs {
		t += x
	}
	return t
}

// fmtAvg formats total/denom with three decimals, rounded half up.
func fmtAvg(total int64, denom int) string {
	d := int64(denom)
	x := (total*1000 + d/2) / d
	return strconv.FormatInt(x/1000, 10) + "." + pad3(x%1000)
}

// fmtTenths formats a value given in tenths with one decimal.
func fmtTenths(x int64) string {
	return strconv.FormatInt(x/10, 10) + "." + strconv.FormatInt(x%10, 10)
}

func pad3(x int64) string {
	s := strconv.FormatInt(x, 10)
	for len(s) < 3 {
		s = "0" + s
	}
	return s
}

func moveString(rec string, off, turns int) string {
	b := make([]byte, turns)
	for t := 0; t < turns; t++ {
		if rec[off+t/8]&(1<<uint(t%8)) != 0 {
			b[t] = 'D'
		} else {
			b[t] = 'C'
		}
	}
	return string(b)
}
