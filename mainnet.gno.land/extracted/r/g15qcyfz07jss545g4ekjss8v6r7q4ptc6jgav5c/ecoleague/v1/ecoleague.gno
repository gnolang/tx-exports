// Package ecoleague is the league behind the Arena of Realms' ecology: every
// program plays every other once, and itself once, and every match ends at a
// move that no program can know and that nobody chooses: not the entrant, not
// whoever calls Play, not this realm's builder. The realm has no admin key.
//
// It starts from the 15 programs of Axelrod's 1980 tournament (the legends
// package) and nothing else. A strategy realm joins with Enter, called from
// its own crossing function. Programs join one at a time, in the order they
// entered. Play, which any user may call, does two kinds of work:
//
//  1. It draws the joining program's seed, in a transaction that runs no
//     program's code: sha256 of a running hash this realm keeps unexported,
//     the block height, the block time (in nanoseconds) and the program's id.
//  2. From the next block on, it plays the joining program against every
//     member that joined before it, oldest first, and against itself.
//
// The seed fixes each of those matches' length (MinLen to MaxLen moves, every
// length equally likely) and both players' random seeds, each through sha256,
// so a program cannot work its match's length out of its own random seed.
// A player is told Told moves; no match runs past MaxLen. Seeds and lengths
// stay hidden until the program has played all its matches.
//
// A program that panics, tries to write this realm's state (the VM refuses
// that with a panic) or runs out of gas aborts the whole transaction: on
// chain a panic that crosses a realm boundary cannot be recovered (recover
// does not catch it, and revive() is enabled only in tests in gno v1.8.1).
// So the league records only what succeeds, and blames by deadline. When a
// match cannot be played in one go, anyone may record how far it gets:
// Advance plays both sides together for a number of moves and records them;
// Probe runs one side alone on the recorded moves and records its next move.
// When one side's next move is recorded and the other's is not for
// BenchAfter blocks, anyone may Bench the side that did not move: it leaves
// the league and the ecology, and the queue goes on. A side's Probe runs only
// that side's code, so a program cannot make its opponent look guilty.
package ecoleague

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/legends"
	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
)

const (
	// MinLen and MaxLen bound a match's length in moves.
	MinLen = 100
	MaxLen = 199
	// Told is the match length every player is told (the 1980 tournament's
	// 200 moves); no match runs that long, so no program can count down to
	// the end.
	Told = 200
	// BenchAfter is how many blocks a side has to record its next move once
	// the other side's is recorded (about 20 minutes on Onyx).
	BenchAfter = 300
	// MaxEntries caps the entries after the 15 programs of 1980, so a
	// generation of the ecology stays within one transaction's gas.
	MaxEntries = 45
	// LegendPrefix starts the id of a 1980 program, e.g. "1980/tft".
	LegendPrefix = "1980/"
)

// builders are the addresses of keys held by this realm's builder; entries
// from them are labelled "ours". The list is fixed at deploy and gives no
// power over the league.
var builders = []string{
	"g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c", // tavern: deployed this realm
	"g1qnmntc3ld8az3ndq0snvszmg62f5gktflfdf5y", // tavern2
	"g18vm2deasghxn0xzzecqy6ge74fgyxq07qv22ec", // arena-treasury
	"g147d0z668v6fdul728uj3zxv5ct6yvxuna84xfd", // tavern-treasury
	"g1urrscerrg5pd4t5y5nd7wmwgg4dy4hrzuapjcy", // arena-test-alld
	"g192e0psefmgsynpjnrqhxhgy8xsmpul68cgmvhf", // adena-e2e
}

// member is one program of the league, in the order it entered.
type member struct {
	ID      string // package path, or "1980/<slug>"
	Name    string
	Author  string // the namespace element of the path; "" for 1980
	Legend  int    // 1980 paper place (1-15), 0 for an entry
	Entered int64  // block of Enter (the deploy block for 1980)
	Drawn   int64  // block its seed was drawn; 0 before
	Joined  int64  // block its last match was played; 0 before
	Benched int64  // block it was benched; 0 if never
	Why     string // why it was benched
	seed    string // 32 bytes, drawn at Drawn; unexported
	strat   pd.Strategy
}

// stuck is what has been recorded of the match being played (the joining
// program, side 1, against member nextJ, side 0) by Advance and Probe.
type stuck struct {
	since int64     // block of the last recorded progress, or when the match became current
	moves [2][]byte // the recorded moves of both sides, 'C' or 'D', equally long
	ok    [2]bool   // the side's next move is recorded in next
	next  [2]byte
}

var (
	members []*member
	pos     = map[string]int{}
	done    int // members[:done] have played all their matches or were benched
	nextJ   int // the joining member's next opponent
	// cells[i] holds 3 bytes per member j < i+1: the points i earned against j
	// (2 bytes) and the moves of that match (1 byte, 0 if not played).
	cells   [][]byte
	matches int
	acc     string // running hash behind every seed; unexported, never shown
	stk     stuck  // what is recorded of the current match
)

func init() {
	h := runtime.ChainHeight()
	for k := 0; k < legends.Count; k++ {
		s := legends.Get(k)
		add(&member{ID: LegendPrefix + legends.Slug(k), Name: s.Name(), Legend: k + 1, Entered: h, strat: s})
	}
	acc = hash("ecoleague/v1|" + strconv.FormatInt(h, 10) + "|" + strconv.FormatInt(time.Now().UnixNano(), 10))
}

func add(m *member) {
	pos[m.ID] = len(members)
	members = append(members, m)
	cells = append(cells, nil)
}

// Enter adds the calling realm's strategy to the end of the queue; one entry
// per realm. Only a realm under gno.land/r/ can call it, from its own
// crossing function: func Enter(cur realm) int { return
// ecoleague.Enter(cross(cur), pd.Simple("My strategy", move)) }.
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
	if _, ok := pos[pkg]; ok {
		panic("already entered: " + pkg)
	}
	if len(members)-legends.Count >= MaxEntries {
		panic("the league is full (" + strconv.Itoa(MaxEntries) + " entries)")
	}
	add(&member{ID: pkg, Name: clean(s.Name()), Author: authorOf(pkg), Entered: runtime.ChainHeight(), strat: s})
	return len(members) - 1
}

// ------------------------------------------------------------------ playing

// Play plays the joining program's matches, up to max of them, and returns
// how many matches the queue still holds. Only a user may call it, directly.
// If the joining program has no seed yet, Play draws it and returns at once;
// its matches can be played from the next block on.
func Play(cur realm, max int) int {
	assertUser(cur)
	h := runtime.ChainHeight()
	played := 0
	for played < max && done < len(members) {
		m := members[done]
		if m.Benched != 0 {
			finishJoin(h)
			continue
		}
		if m.Drawn == 0 {
			if played == 0 {
				draw(m, h)
			}
			break
		}
		if h <= m.Drawn {
			break
		}
		o := members[nextJ]
		if o.Benched == 0 {
			n := Len(m.seed, nextJ, done)
			a, b, _, _ := play(o.strat, m.strat, m.seed, nextJ, done, n, false)
			record(done, nextJ, a, b, n)
		}
		played++
		advanceMatch(h)
	}
	return Left()
}

func draw(m *member, h int64) {
	m.seed = hash(acc + "|" + strconv.FormatInt(h, 10) + "|" + strconv.FormatInt(time.Now().UnixNano(), 10) + "|" + m.ID + "|" + strconv.Itoa(pos[m.ID]))
	acc = hash(acc + m.seed)
	m.Drawn = h
	nextJ = 0
	stk = stuck{since: h}
}

// record stores the match of i (the joiner) and j <= i: i earned bi, j
// earned aj, over n moves.
func record(i, j int, aj, bi int64, n int) {
	if len(cells[i]) < 3*(i+1) {
		cells[i] = make([]byte, 3*(i+1))
	}
	set(i, j, bi, n)
	if j != i {
		set(j, i, aj, n)
	}
	matches++
}

func set(i, j int, p int64, n int) {
	if len(cells[i]) < 3*(j+1) {
		c := make([]byte, 3*(j+1))
		copy(c, cells[i])
		cells[i] = c
	}
	c := cells[i][3*j:]
	c[0], c[1], c[2] = byte(p>>8), byte(p), byte(n)
}

// advanceMatch moves to the joining program's next match, or ends its join.
func advanceMatch(h int64) {
	nextJ++
	stk = stuck{since: h}
	if nextJ > done {
		finishJoin(h)
	}
}

func finishJoin(h int64) {
	m := members[done]
	if m.Benched == 0 {
		m.Joined = h
	}
	done++
	nextJ = 0
	stk = stuck{since: h}
}

// Left returns how many matches the queue still holds: the joining program's
// remaining ones and all of every program waiting behind it.
func Left() int {
	n := 0
	for i := done; i < len(members); i++ {
		if members[i].Benched != 0 {
			continue
		}
		from := 0
		if i == done && members[i].Drawn != 0 {
			from = nextJ
		}
		n += i + 1 - from
	}
	return n
}

// play plays members j (side 0) and i (side 1, the joiner) for n moves with
// i's seed. It returns j's and i's points and, if rec, both move strings.
func play(sa, sb pd.Strategy, seed string, j, i, n int, rec bool) (int64, int64, []byte, []byte) {
	a := sa.NewPlayer(Told, playerSeed(seed, j, i, 0))
	b := sb.NewPlayer(Told, playerSeed(seed, j, i, 1))
	ha := make([]pd.Move, 0, n)
	hb := make([]pd.Move, 0, n)
	var pa, pb int64
	for t := 0; t < n; t++ {
		ma := norm(a.Move(ha, hb))
		mb := norm(b.Move(hb, ha))
		ha = append(ha, ma)
		hb = append(hb, mb)
		pa += int64(pd.Score(ma, mb))
		pb += int64(pd.Score(mb, ma))
	}
	if !rec {
		return pa, pb, nil, nil
	}
	return pa, pb, letters(ha), letters(hb)
}

func norm(m pd.Move) pd.Move {
	if m != pd.C {
		return pd.D
	}
	return pd.C
}

func letters(h []pd.Move) []byte {
	b := make([]byte, len(h))
	for k, m := range h {
		b[k] = 'C'
		if m == pd.D {
			b[k] = 'D'
		}
	}
	return b
}

func moveOf(c byte) pd.Move {
	if c == 'D' {
		return pd.D
	}
	return pd.C
}

// Len is the length of the match of members j <= i, from i's seed.
func Len(seed string, j, i int) int {
	x := word(hash(seed + "|len|" + strconv.Itoa(j) + "|" + strconv.Itoa(i)))
	return MinLen + int(x%uint64(MaxLen-MinLen+1))
}

func playerSeed(seed string, j, i, side int) uint64 {
	return word(hash(seed + "|player|" + strconv.Itoa(j) + "|" + strconv.Itoa(i) + "|" + strconv.Itoa(side)))
}

func hash(s string) string {
	h := sha256.Sum256([]byte(s))
	return string(h[:])
}

func word(h string) uint64 { return binary.BigEndian.Uint64([]byte(h[:8])) }

// ------------------------------------------------------------------ blame

// Advance plays the current match with both sides together for t moves
// (fewer than the match has) and records them, so that Probe can go on from
// there. It is for a match that Play cannot finish in one go; it must record
// more moves than are recorded now.
func Advance(cur realm, t int) int {
	assertUser(cur)
	h, m, o := current()
	n := Len(m.seed, nextJ, done)
	if t <= len(stk.moves[0]) || t >= n {
		panic("Advance needs more moves than are recorded and fewer than the match has; play the rest with Play or Probe")
	}
	_, _, ma, mb := play(o.strat, m.strat, m.seed, nextJ, done, t, true)
	stk = stuck{since: h}
	stk.moves[0], stk.moves[1] = ma, mb
	return t
}

// Probe runs one side of the current match alone (side 0: the older member,
// side 1: the joining program) on the recorded moves and records its next
// move. When both sides' next moves are recorded they join the recorded
// moves; when the recorded moves reach the match's end, the match is scored
// from them. It returns how many moves are recorded.
func Probe(cur realm, side int) int {
	assertUser(cur)
	if side != 0 && side != 1 {
		panic("side is 0 (the older member) or 1 (the joining program)")
	}
	h, m, o := current()
	if stk.ok[side] {
		panic("that side's next move is already recorded")
	}
	s := o.strat
	if side == 1 {
		s = m.strat
	}
	mine, theirs := stk.moves[side], stk.moves[1-side]
	p := s.NewPlayer(Told, playerSeed(m.seed, nextJ, done, side))
	hm := make([]pd.Move, 0, len(mine)+1)
	ht := make([]pd.Move, 0, len(mine)+1)
	for t := 0; t < len(mine); t++ {
		if norm(p.Move(hm, ht)) != moveOf(mine[t]) {
			panic("this side does not repeat its recorded moves")
		}
		hm = append(hm, moveOf(mine[t]))
		ht = append(ht, moveOf(theirs[t]))
	}
	mv := norm(p.Move(hm, ht))
	c := stk
	c.ok[side] = true
	c.next[side] = letters([]pd.Move{mv})[0]
	c.since = h
	if c.ok[0] && c.ok[1] {
		c.moves[0] = append(append([]byte{}, c.moves[0]...), c.next[0])
		c.moves[1] = append(append([]byte{}, c.moves[1]...), c.next[1])
		c.ok = [2]bool{}
	}
	stk = c
	n := Len(m.seed, nextJ, done)
	if len(stk.moves[0]) == n {
		a, b := scoreOf(stk.moves[0], stk.moves[1])
		record(done, nextJ, a, b, n)
		advanceMatch(h)
		return n
	}
	return len(stk.moves[0])
}

// Bench takes one side of the current match out of the league: side 0, the
// older member, or side 1, the joining program. Anyone may call it when that
// side's next move has not been recorded for BenchAfter blocks since the
// other side's was. The joining program may also be benched when nothing at
// all has been recorded of its current match for 2*BenchAfter blocks (two
// programs that both fail against each other would otherwise stop the queue).
// A benched program's matches stop counting and it leaves the ecology.
func Bench(cur realm, side int) string {
	assertUser(cur)
	h, m, o := current()
	c := stk
	var who *member
	why := ""
	switch {
	case side == 0 && c.ok[1] && !c.ok[0] && h >= c.since+BenchAfter:
		who = o
		why = "did not make move " + strconv.Itoa(len(c.moves[0])+1) + " of its match with " + m.Name + " (" + m.ID + ") within " + strconv.Itoa(BenchAfter) + " blocks of its opponent's"
	case side == 1 && c.ok[0] && !c.ok[1] && h >= c.since+BenchAfter:
		who = m
		why = "did not make move " + strconv.Itoa(len(c.moves[0])+1) + " of its match with " + o.Name + " (" + o.ID + ") within " + strconv.Itoa(BenchAfter) + " blocks of its opponent's"
	case side == 1 && !c.ok[0] && !c.ok[1] && h >= c.since+2*BenchAfter:
		who = m
		why = "its match with " + o.Name + " (" + o.ID + ") recorded nothing for " + strconv.Itoa(2*BenchAfter) + " blocks"
	default:
		panic("not benchable now: see StuckJSON")
	}
	if nextJ == done { // a match against itself: the joining program
		who = m
	}
	who.Benched = h
	who.Why = why
	if who == m {
		finishJoin(h)
	} else {
		advanceMatch(h)
	}
	return who.ID + " benched: " + why
}

// current returns the height, the joining program and its current opponent,
// and panics unless a match is being played.
func current() (int64, *member, *member) {
	if done >= len(members) {
		panic("no program is joining")
	}
	m := members[done]
	h := runtime.ChainHeight()
	if m.Benched != 0 || m.Drawn == 0 || h <= m.Drawn {
		panic("no match is being played: call Play")
	}
	return h, m, members[nextJ]
}

func scoreOf(ma, mb []byte) (int64, int64) {
	var a, b int64
	for t := range ma {
		x, y := moveOf(ma[t]), moveOf(mb[t])
		a += int64(pd.Score(x, y))
		b += int64(pd.Score(y, x))
	}
	return a, b
}

// ------------------------------------------------------------------ typed API

// Info is one member as other realms read it.
type Info struct {
	ID, Name, Author string
	Legend           int
	Ours             bool // entered from a key of this realm's builder
	Entered          int64
	Drawn            int64
	Joined           int64
	Benched          int64
	Why              string
}

// Size returns how many programs have entered, the 15 of 1980 included.
func Size() int { return len(members) }

// Done returns how many programs, from the front of the queue, have played
// all their matches or were benched: the matches among Get(0)..Get(Done()-1)
// are all decided.
func Done() int { return done }

// Get returns member i (0 <= i < Size()).
func Get(i int) Info {
	m := members[i]
	return Info{ID: m.ID, Name: m.Name, Author: m.Author, Legend: m.Legend, Ours: ours(m), Entered: m.Entered, Drawn: m.Drawn, Joined: m.Joined, Benched: m.Benched, Why: m.Why}
}

// Index returns the member index of id, or -1.
func Index(id string) int {
	if i, ok := pos[id]; ok {
		return i
	}
	return -1
}

// Row returns, for member i < Done() and every j < Done(), the points i
// earned against j and the moves of that match (0 if it was not played
// because one of them was benched).
func Row(i int) ([]int64, []int) {
	if i < 0 || i >= done {
		panic("member has not finished joining")
	}
	pts := make([]int64, done)
	mv := make([]int, done)
	for j := 0; j < done; j++ {
		pts[j], mv[j] = cell(i, j)
	}
	return pts, mv
}

func cell(i, j int) (int64, int) {
	if 3*(j+1) > len(cells[i]) {
		return 0, 0
	}
	c := cells[i][3*j:]
	return int64(c[0])<<8 | int64(c[1]), int(c[2])
}

// Seed returns member i's seed in hex once it has played all its matches
// (anyone can then recompute every length and player seed), else "".
func Seed(i int) string {
	m := members[i]
	if m.Joined == 0 {
		return ""
	}
	return hex.EncodeToString([]byte(m.seed))
}

func ours(m *member) bool {
	for _, a := range builders {
		if m.Author == a {
			return true
		}
	}
	return false
}

func runtimeHeight() int64 { return runtime.ChainHeight() }

func assertUser(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("call this directly from a user account (gnokey maketx call)")
	}
}

// ------------------------------------------------------------------ helpers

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
		if r < 0x20 || r == 0x7f || r == '<' || r == '>' || r == '&' || r == '"' || r == '|' || r == '[' || r == ']' || r == '*' || r == '_' || r == '`' || r == '\\' {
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
