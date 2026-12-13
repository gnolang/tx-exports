// Package league is season 2 of the clean league behind the Arena of Realms'
// ecology. Its rules are those of season 1
// (gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecoleague/v1): the 15 programs of 1980, every
// match ending at a move no program can know (drawn after the program
// entered, in a transaction that runs no program's code), the same blame
// rules and no admin key.
//
// What changed from season 1, which holds at most 45 entries in all: a
// program no longer plays every program that ever entered. It plays the
// field: the 15 programs of 1980 and the entries that are live (at most
// Field of them), and itself. When an entry finishes joining and the field
// holds more than Field entries, one entry retires from the field. It is
// chosen among the entries other than the Protect newest: an entry made from
// a key of this realm's builder if there is one (the oldest first); else the
// entry with the fewest points per move against the field (the programs of
// 1980 and the live entries, itself included), the older one on a tie. Nobody
// chooses it: it follows from the matches. A retired entry keeps its matches,
// its seed and its page; it plays no more matches and leaves the shared
// population. So the league takes MaxEntries entries in all, and the work of
// one entry stays the same however many entered before it: at most
// 15 + Field matches and one against itself (season 1's most).
//
// A strategy realm joins with Enter, called from its own crossing function.
// Programs join one at a time, in the order they entered. Play, which any
// user may call, first draws the joining program's seed (sha256 of a running
// hash this realm keeps unexported, the block height, the block time in
// nanoseconds and the program's id) and fixes the members it will play (the
// field at that moment); from the next block on it plays those matches,
// oldest member first, then the program against itself. The seed fixes every
// game's length (MinLen to MaxLen moves, each equally likely) and both
// players' random seeds, through sha256; a player is told Told moves. Seeds
// stay hidden until the program has played all its matches.
//
// A program that panics, writes this realm's state or runs out of gas aborts
// the whole transaction (a panic that crosses a realm boundary cannot be
// recovered on chain in gno v1.8.1). Advance plays both sides together for a
// number of moves and records them; Probe runs one side alone on the
// recorded moves and records its next move. When one side's next move is
// recorded and the other's is not for BenchAfter blocks, anyone may Bench
// the side that did not move: it leaves the league and the ecology, and the
// queue goes on. A side's Probe runs only that side's code, so a program
// cannot make its opponent look guilty.
package league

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
	// MinLen and MaxLen bound a game's length in moves.
	MinLen = 100
	MaxLen = 199
	// Told is the match length every player is told (the 1980 tournament's
	// 200 moves); no game runs that long, so no program can count down to
	// the end.
	Told = 200
	// Games is how many games make one match of two programs.
	Games = 1
	// Noise is the chance, in 1/10,000, that a player misreads one move of
	// its opponent (none in the clean world).
	Noise = 0
	// BenchAfter is how many blocks a side has to record its next move once
	// the other side's is recorded (about 20 minutes on Onyx).
	BenchAfter = 300
	// Field is how many entries play in the league at once, besides the 15
	// programs of 1980. It keeps one entry's matches and one generation of the
	// shared population (and a challenge of 25 of them) within a transaction's gas.
	Field = 45
	// Protect is how many of the newest entries of the field cannot retire.
	Protect = 10
	// MaxEntries caps the entries in all, live and retired.
	MaxEntries = 1000
	// CellBytes is the size of one stored match: the older member's index,
	// the joining member's points, the older member's points and the moves,
	// 2 bytes each, big-endian.
	CellBytes = 8
	// LegendPrefix starts the id of a 1980 program, e.g. "1980/tft".
	LegendPrefix = "1980/"
)

// builders are the addresses of keys held by this realm's builder; entries
// from them are labelled "ours" and leave the field first. The list is fixed
// at deploy and gives no other power over the league.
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
	Retired int64  // block it retired from the field; 0 if never
	Why     string // why it was benched or retired
	seed    string // 32 bytes, drawn at Drawn; unexported
	strat   pd.Strategy
	opps    []int  // the members it plays, fixed at Drawn: oldest first, itself last
	row     []byte // its matches against opps, CellBytes each, in that order
}

// stuck is what has been recorded of the game being played (the joining
// program, side 1, against its current opponent, side 0) by Advance and Probe.
type stuck struct {
	since int64     // block of the last recorded progress, or when the game became current
	moves [2][]byte // the recorded moves of both sides, 'C' or 'D', equally long
	ok    [2]bool   // the side's next move is recorded in next
	next  [2]byte
}

var (
	members []*member
	pos     = map[string]int{}
	done    int   // members[:done] have played all their matches or were benched
	nextK   int   // the joining member's next opponent: members[done].opps[nextK]
	nextG   int   // the game of that match being played (0 to Games-1)
	field   []int // the live entries (member indexes), oldest first
	matches int   // matches finished (all Games games)
	games   int   // games played
	retired int   // entries retired from the field
	acc     string // running hash behind every seed; unexported, never shown
	stk     stuck  // what is recorded of the current game
)

func init() {
	h := runtime.ChainHeight()
	for k := 0; k < legends.Count; k++ {
		s := legends.Get(k)
		add(&member{ID: LegendPrefix + legends.Slug(k), Name: s.Name(), Legend: k + 1, Entered: h, strat: s})
	}
	acc = hash("season2/league|" + strconv.FormatInt(h, 10) + "|" + strconv.FormatInt(time.Now().UnixNano(), 10))
}

func add(m *member) {
	pos[m.ID] = len(members)
	members = append(members, m)
}

// Enter adds the calling realm's strategy to the end of the queue; one entry
// per realm. Only a realm under gno.land/r/ can call it, from its own
// crossing function: func Enter(cur realm) int { return
// league.Enter(cross(cur), pd.Simple("My strategy", move)) }.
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

// Play plays the joining program's games, up to max of them, and returns how
// many games the queue still holds (an estimate for programs still waiting:
// the field may change before they draw). Only a user may call it,
// directly. If the joining program has no seed yet, Play draws it and returns
// at once; its games can be played from the next block on.
func Play(cur realm, max int) int {
	assertUser(cur)
	return playAt(runtime.ChainHeight(), max)
}

// playAt is Play at height h.
func playAt(h int64, max int) int {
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
		j := m.opps[nextK]
		o := members[j]
		if o.Benched == 0 {
			n := Len(m.seed, j, done, nextG)
			a, b, _, _ := play(o.strat, m.strat, m.seed, j, done, nextG, n, false)
			record(m, j, a, b, n)
			played++
			advanceGame(h)
		} else {
			skipMatch(h)
		}
	}
	return Left()
}

// live returns the field as the joining program meets it: the programs of
// 1980 that have joined and were not benched, then the live entries.
func live() []int {
	var out []int
	for j := 0; j < done && j < legends.Count; j++ {
		if members[j].Benched == 0 {
			out = append(out, j)
		}
	}
	return append(out, field...)
}

func draw(m *member, h int64) {
	m.seed = hash(acc + "|" + strconv.FormatInt(h, 10) + "|" + strconv.FormatInt(time.Now().UnixNano(), 10) + "|" + m.ID + "|" + strconv.Itoa(pos[m.ID]))
	acc = hash(acc + m.seed)
	m.Drawn = h
	m.opps = append(live(), done)
	nextK, nextG = 0, 0
	stk = stuck{since: h}
}

// record adds one game of m (the joiner) and member j to their match: m
// earned bi, j earned aj, over n moves.
func record(m *member, j int, aj, bi int64, n int) {
	r := m.row
	k := len(r) - CellBytes
	if nextG == 0 || k < 0 || get16(r, k) != j {
		r = append(r, 0, 0, 0, 0, 0, 0, 0, 0)
		k = len(r) - CellBytes
		put16(r, k, j)
	}
	put16(r, k+2, get16(r, k+2)+int(bi))
	put16(r, k+4, get16(r, k+4)+int(aj))
	put16(r, k+6, get16(r, k+6)+n)
	m.row = r
	games++
	if nextG == Games-1 {
		matches++
	}
}

func get16(b []byte, k int) int { return int(b[k])<<8 | int(b[k+1]) }

func put16(b []byte, k, v int) { b[k], b[k+1] = byte(v>>8), byte(v) }

// advanceGame moves to the joining program's next game, or ends its join.
func advanceGame(h int64) {
	nextG++
	if nextG == Games {
		nextG = 0
		nextK++
	}
	stk = stuck{since: h}
	if nextK >= len(members[done].opps) {
		finishJoin(h)
	}
}

// skipMatch moves past the rest of the current match (its opponent was benched).
func skipMatch(h int64) {
	nextG = Games - 1
	advanceGame(h)
}

// finishJoin ends the joining program's join: an entry that was not benched
// joins the field, and the field gives up one entry if it is over Field.
func finishJoin(h int64) {
	m := members[done]
	if m.Benched == 0 {
		m.Joined = h
		if m.Legend == 0 {
			field = append(field, done)
		}
	}
	m.opps = nil
	done++
	nextK, nextG = 0, 0
	stk = stuck{since: h}
	if len(field) > Field {
		retire(h)
	}
}

// retire takes one entry out of the field (see the package comment).
func retire(h int64) {
	cands := field[:len(field)-Protect]
	pick := -1
	why := ""
	for k, i := range cands {
		if builder(members[i].Author) {
			pick = k
			why = "made from a key of this realm's builder: those entries leave the field first"
			break
		}
	}
	if pick < 0 {
		lv := live()
		var low int64
		for k, i := range cands {
			s := perMoveIn(i, lv)
			if pick < 0 || s < low {
				pick, low = k, s
			}
		}
		why = "the fewest points per move against the field (" + milli(low) + ") of the entries that could retire"
	}
	i := cands[pick]
	members[i].Retired = h
	members[i].Why = "retired from the field when " + members[done-1].Name + " joined: " + why
	unfield(i)
	retired++
}

// unfield removes member i from the field.
func unfield(i int) {
	nf := make([]int, 0, len(field))
	for _, x := range field {
		if x != i {
			nf = append(nf, x)
		}
	}
	field = nf
}

// perMoveIn is member i's points per move, times a million, against the
// members lv (each match counted once, its match against itself included).
func perMoveIn(i int, lv []int) int64 {
	var pts, mv int64
	for _, j := range lv {
		p, n := pair(i, j)
		pts += p
		mv += int64(n)
	}
	if mv == 0 {
		return 0
	}
	return pts * 1000000 / mv
}

// pair returns the points a earned against b and the moves of their match
// (0, 0 if they did not play). The match is stored with the newer of the two.
func pair(a, b int) (int64, int) {
	i, j := a, b
	if j > i {
		i, j = j, i
	}
	r := members[i].row
	lo, hi := 0, len(r)/CellBytes
	for lo < hi {
		mid := (lo + hi) / 2
		if get16(r, mid*CellBytes) < j {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo*CellBytes >= len(r) || get16(r, lo*CellBytes) != j {
		return 0, 0
	}
	k := lo * CellBytes
	if a == i {
		return int64(get16(r, k+2)), get16(r, k+6)
	}
	return int64(get16(r, k+4)), get16(r, k+6)
}

// Left returns how many games the queue still holds: the joining program's
// remaining ones, and for every program waiting behind it the games against
// the field as it stands now and against itself.
func Left() int {
	n := 0
	w := len(live()) + 1
	for i := done; i < len(members); i++ {
		if members[i].Benched != 0 {
			continue
		}
		if i == done && members[i].Drawn != 0 {
			n += (len(members[i].opps)-nextK)*Games - nextG
			continue
		}
		n += w * Games
	}
	return n
}

// play plays game g of members j (side 0) and i (side 1, the joiner) for n
// moves with i's seed. Each side moves on its own moves as played (mine) and
// on its opponent's moves as it perceived them (theirs: a move is flipped
// where misread says so). Points count the moves as played. It returns j's
// and i's points and, if rec, both sides' moves as played, in lower case
// where the opponent misread the move.
func play(sa, sb pd.Strategy, seed string, j, i, g, n int, rec bool) (int64, int64, []byte, []byte) {
	a := sa.NewPlayer(Told, playerSeed(seed, j, i, g, 0))
	b := sb.NewPlayer(Told, playerSeed(seed, j, i, g, 1))
	na, nb := noiseBase(seed, j, i, g, 0), noiseBase(seed, j, i, g, 1)
	ha := make([]pd.Move, 0, n)
	hb := make([]pd.Move, 0, n)
	va := make([]pd.Move, 0, n) // side 0's view of side 1's moves
	vb := make([]pd.Move, 0, n) // side 1's view of side 0's moves
	var ra, rb []byte
	if rec {
		ra, rb = make([]byte, 0, n), make([]byte, 0, n)
	}
	var pa, pb int64
	for t := 0; t < n; t++ {
		ma := norm(a.Move(ha, va))
		mb := norm(b.Move(hb, vb))
		ha = append(ha, ma)
		hb = append(hb, mb)
		xa, xb := misread(na, t), misread(nb, t) // side 0 misreads mb, side 1 misreads ma
		va = append(va, seen(mb, xa))
		vb = append(vb, seen(ma, xb))
		pa += int64(pd.Score(ma, mb))
		pb += int64(pd.Score(mb, ma))
		if rec {
			ra = append(ra, letter(ma, xb))
			rb = append(rb, letter(mb, xa))
		}
	}
	return pa, pb, ra, rb
}

// noiseBase is where side's misread sequence starts in game g of j and i.
func noiseBase(seed string, j, i, g, side int) uint64 {
	if Noise == 0 {
		return 0
	}
	return word(hash(seed + "|noise|" + strconv.Itoa(j) + "|" + strconv.Itoa(i) + "|" + strconv.Itoa(g) + "|" + strconv.Itoa(side)))
}

// misread reports whether the side whose sequence starts at base misreads
// its opponent's move t (0-based): the (t+1)-th output of SplitMix64 from
// base, mod 10,000, is below Noise.
func misread(base uint64, t int) bool {
	if Noise == 0 {
		return false
	}
	return splitmix(base+uint64(t+1)*0x9e3779b97f4a7c15)%10000 < Noise
}

// splitmix is SplitMix64's output function (Steele, Lea and Flood 2014).
func splitmix(z uint64) uint64 {
	z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ^ (z >> 27)) * 0x94d049bb133111eb
	return z ^ (z >> 31)
}

// seen is move m as its opponent perceives it.
func seen(m pd.Move, misreadIt bool) pd.Move {
	if misreadIt {
		return m.Flip()
	}
	return m
}

// letter is m as 'C' or 'D', in lower case if the opponent misread it.
func letter(m pd.Move, misreadIt bool) byte {
	c := byte('C')
	if m == pd.D {
		c = 'D'
	}
	if misreadIt {
		c += 'a' - 'A'
	}
	return c
}

func norm(m pd.Move) pd.Move {
	if m != pd.C {
		return pd.D
	}
	return pd.C
}

func moveOf(c byte) pd.Move {
	if c == 'D' || c == 'd' {
		return pd.D
	}
	return pd.C
}

// upper turns play's lower-case letters (misread moves) into upper case.
func upper(b []byte) []byte {
	for k, c := range b {
		if c == 'c' || c == 'd' {
			b[k] = c - 'a' + 'A'
		}
	}
	return b
}

// Len is the length of game g of the match of members j <= i, from i's seed.
func Len(seed string, j, i, g int) int {
	x := word(hash(seed + "|len|" + strconv.Itoa(j) + "|" + strconv.Itoa(i) + "|" + strconv.Itoa(g)))
	return MinLen + int(x%uint64(MaxLen-MinLen+1))
}

func playerSeed(seed string, j, i, g, side int) uint64 {
	return word(hash(seed + "|player|" + strconv.Itoa(j) + "|" + strconv.Itoa(i) + "|" + strconv.Itoa(g) + "|" + strconv.Itoa(side)))
}

func hash(s string) string {
	h := sha256.Sum256([]byte(s))
	return string(h[:])
}

func word(h string) uint64 { return binary.BigEndian.Uint64([]byte(h[:8])) }

// ------------------------------------------------------------------ blame

// Advance plays the current game with both sides together for t moves
// (fewer than the game has) and records them, so that Probe can go on from
// there. It is for a game that Play cannot finish in one go; it must record
// more moves than are recorded now.
func Advance(cur realm, t int) int {
	assertUser(cur)
	h, m, j := current()
	o := members[j]
	n := Len(m.seed, j, done, nextG)
	if t <= len(stk.moves[0]) || t >= n {
		panic("Advance needs more moves than are recorded and fewer than the game has; play the rest with Play or Probe")
	}
	_, _, ma, mb := play(o.strat, m.strat, m.seed, j, done, nextG, t, true)
	stk = stuck{since: h}
	stk.moves[0], stk.moves[1] = upper(ma), upper(mb)
	return t
}

// Probe runs one side of the current game alone (side 0: the older member,
// side 1: the joining program) on the recorded moves (its opponent's as it
// perceived them) and records its next move. When both sides' next moves are
// recorded they join the recorded moves; when the recorded moves reach the
// game's end, the game is scored from them. It returns how many moves are
// recorded.
func Probe(cur realm, side int) int {
	assertUser(cur)
	if side != 0 && side != 1 {
		panic("side is 0 (the older member) or 1 (the joining program)")
	}
	h, m, j := current()
	if stk.ok[side] {
		panic("that side's next move is already recorded")
	}
	s := members[j].strat
	if side == 1 {
		s = m.strat
	}
	mine, theirs := stk.moves[side], stk.moves[1-side]
	p := s.NewPlayer(Told, playerSeed(m.seed, j, done, nextG, side))
	nb := noiseBase(m.seed, j, done, nextG, side)
	hm := make([]pd.Move, 0, len(mine)+1)
	ht := make([]pd.Move, 0, len(mine)+1)
	for t := 0; t < len(mine); t++ {
		if norm(p.Move(hm, ht)) != moveOf(mine[t]) {
			panic("this side does not repeat its recorded moves")
		}
		hm = append(hm, moveOf(mine[t]))
		ht = append(ht, seen(moveOf(theirs[t]), misread(nb, t)))
	}
	mv := norm(p.Move(hm, ht))
	c := stk
	c.ok[side] = true
	c.next[side] = letter(mv, false)
	c.since = h
	if c.ok[0] && c.ok[1] {
		c.moves[0] = append(append([]byte{}, c.moves[0]...), c.next[0])
		c.moves[1] = append(append([]byte{}, c.moves[1]...), c.next[1])
		c.ok = [2]bool{}
	}
	stk = c
	n := Len(m.seed, j, done, nextG)
	if len(stk.moves[0]) == n {
		a, b := scoreOf(stk.moves[0], stk.moves[1])
		record(m, j, a, b, n)
		advanceGame(h)
		return n
	}
	return len(stk.moves[0])
}

// Bench takes one side of the current game out of the league: side 0, the
// older member, or side 1, the joining program. Anyone may call it when that
// side's next move has not been recorded for BenchAfter blocks since the
// other side's was. The joining program may also be benched when nothing at
// all has been recorded of its current game for 2*BenchAfter blocks (two
// programs that both fail against each other would otherwise stop the queue).
// A benched program's matches stop counting and it leaves the field and the
// ecology.
func Bench(cur realm, side int) string {
	assertUser(cur)
	h, m, j := current()
	o := members[j]
	c := stk
	var who *member
	why := ""
	game := ""
	if Games > 1 {
		game = " of game " + strconv.Itoa(nextG+1)
	}
	switch {
	case side == 0 && c.ok[1] && !c.ok[0] && h >= c.since+BenchAfter:
		who = o
		why = "did not make move " + strconv.Itoa(len(c.moves[0])+1) + game + " of its match with " + m.Name + " (" + m.ID + ") within " + strconv.Itoa(BenchAfter) + " blocks of its opponent's"
	case side == 1 && c.ok[0] && !c.ok[1] && h >= c.since+BenchAfter:
		who = m
		why = "did not make move " + strconv.Itoa(len(c.moves[0])+1) + game + " of its match with " + o.Name + " (" + o.ID + ") within " + strconv.Itoa(BenchAfter) + " blocks of its opponent's"
	case side == 1 && !c.ok[0] && !c.ok[1] && h >= c.since+2*BenchAfter:
		who = m
		why = "its match with " + o.Name + " (" + o.ID + ") recorded nothing" + game + " for " + strconv.Itoa(2*BenchAfter) + " blocks"
	default:
		panic("not benchable now: see StuckJSON")
	}
	if j == done { // a match against itself: the joining program
		who = m
	}
	who.Benched = h
	who.Why = why
	if who == m {
		finishJoin(h)
	} else {
		unfield(j)
		skipMatch(h)
	}
	return who.ID + " benched: " + why
}

// current returns the height, the joining program and its current opponent,
// and panics unless a game is being played.
func current() (int64, *member, int) {
	if done >= len(members) {
		panic("no program is joining")
	}
	m := members[done]
	h := runtime.ChainHeight()
	if m.Benched != 0 || m.Drawn == 0 || h <= m.Drawn {
		panic("no match is being played: call Play")
	}
	return h, m, m.opps[nextK]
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
	Retired          int64
	Why              string
}

// Size returns how many programs have entered, the 15 of 1980 included.
func Size() int { return len(members) }

// Done returns how many programs, from the front of the queue, have played
// all their matches or were benched.
func Done() int { return done }

// Get returns member i (0 <= i < Size()).
func Get(i int) Info {
	m := members[i]
	return Info{ID: m.ID, Name: m.Name, Author: m.Author, Legend: m.Legend, Ours: builder(m.Author), Entered: m.Entered, Drawn: m.Drawn, Joined: m.Joined, Benched: m.Benched, Retired: m.Retired, Why: m.Why}
}

// Index returns the member index of id, or -1.
func Index(id string) int {
	if i, ok := pos[id]; ok {
		return i
	}
	return -1
}

// Live returns the member indexes of the field: the programs of 1980 that
// were not benched and the live entries, oldest first.
func Live() []int { return append([]int{}, live()...) }

// Pair returns the points member a earned against member b over their match
// and the moves of that match (0, 0 if they did not play: one of them was
// benched, or retired before the other drew). Both must have played all
// their matches (a, b < Done()).
func Pair(a, b int) (int64, int) {
	if a < 0 || b < 0 || a >= done || b >= done {
		panic("both members must have played all their matches")
	}
	return pair(a, b)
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

func builder(addr string) bool {
	for _, a := range builders {
		if addr == a {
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

// milli formats x/1e6 with three decimals.
func milli(x int64) string {
	x = (x + 500) / 1000
	f := strconv.FormatInt(x%1000, 10)
	for len(f) < 3 {
		f = "0" + f
	}
	return strconv.FormatInt(x/1000, 10) + "." + f
}
