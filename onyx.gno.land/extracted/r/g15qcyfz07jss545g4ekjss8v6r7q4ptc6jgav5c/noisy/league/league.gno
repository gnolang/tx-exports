// Package league is the noisy world's league behind the Arena of Realms'
// ecology: the league of gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecoleague/v1 (the same
// programs of 1980, match lengths, seeds drawn after entry and blame rules),
// with one change: every move a player makes has a Noise in 10,000 chance
// (1%) of being misperceived by its opponent. That is Axelrod's own noise
// run: "the first round of the tournament was run again with the
// modification that every choice had a 1 percent chance of being misperceived
// by the other player" (The Evolution of Cooperation, 1984, pp. 182-183).
// A misperceived move is seen as the other move in the opponent's history
// (theirs); the player's own history (mine) and the points are the moves as
// played. With noise a single misread starts an echo of retaliations between
// two Tit for Tats, which a more generous program ends (Molander 1985, "The
// optimal level of generosity in a selfish, uncertain environment", Journal of
// Conflict Resolution 29; Nowak and Sigmund 1992, "Tit for tat in
// heterogeneous populations", Nature 355).
//
// Which moves are misread is fixed by the match's seed, drawn after the
// program entered (see below): for side s of the match of members j and i, a
// SplitMix64 sequence starts at the first 8 bytes of
// sha256(seed + "|noise|" + j + "|" + i + "|" + s), and move t is misread
// when the sequence's (t+1)-th output mod 10,000 is below Noise. Anyone can
// recompute every misread from the seed, which is shown once the program has
// played all its matches (Seed, MatchJSON). The draw does not depend on the
// moves, so no program can steer it.
//
// One more difference from the clean league: a match is Games (5) games, each
// with its own length, player seeds and misreads, as in Axelrod's first round
// (five games per pair), which his noise run replayed. With noise one game is
// a lottery of where the misreads fall; five average it out.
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
// The seed fixes each game's length (MinLen to MaxLen moves, every length
// equally likely), both players' random seeds and the misreads, each
// through sha256, so a program cannot work its match's length out of its own
// random seed. A player is told Told moves; no match runs past MaxLen. Seeds
// and lengths stay hidden until the program has played all its matches.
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
// the league and the noisy ecology, and the queue goes on. A side's Probe runs
// only that side's code, so a program cannot make its opponent look guilty.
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
	// Noise is the chance, in 1/10,000, that a player misreads one move of its
	// opponent: 100 is Axelrod's 1% (1984, pp. 182-183).
	Noise = 100
	// Games is how many games make one match of two programs, as in Axelrod's
	// first round, which the noise run replayed (five games per pair). Each
	// game has its own length, player seeds and misreads; the match's points
	// and moves are the sums over its games.
	Games = 5
	// CellBytes is the size of one stored result: points (2 bytes) and
	// moves (2 bytes), big-endian.
	CellBytes = 4
)

// builders are the addresses of keys held by this realm's builder, and of the
// app's guest keys its own test entries were made with; entries from them are
// labelled "ours". The list is fixed at deploy. A builder key may also Mark
// an entry as the builder's test entry; that changes the label and nothing
// else, and gives no power over the league.
var builders = []string{
	"g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c", // tavern: deployed this realm
	"g1qnmntc3ld8az3ndq0snvszmg62f5gktflfdf5y", // tavern2
	"g18vm2deasghxn0xzzecqy6ge74fgyxq07qv22ec", // arena-treasury
	"g147d0z668v6fdul728uj3zxv5ct6yvxuna84xfd", // tavern-treasury
	"g1urrscerrg5pd4t5y5nd7wmwgg4dy4hrzuapjcy", // arena-test-alld
	"g192e0psefmgsynpjnrqhxhgy8xsmpul68cgmvhf", // adena-e2e
	"g15fyutgex2d58etv2y62dlcuwmd45vhxys34vr3", // guest key of builder test entries (Generous Tit for Tat)
	"g17fudfr8ry7wgcq2mt238ujwmrzheuqjv2x6hxj", // guest key of a builder test entry (Two-Betrayal Forgiver)
	"g18uvw4247za7akztt70c3sygvsq6xts0mvekwy5", // guest key of a builder test entry (Patient Echo)
	"g1wj8z45slz650dryzphy2teds0lptcayntalqlq", // guest key of a builder test entry (Three-Strike Copy)
	"g1t4cvrf5hgw5j248t8k9paegyh6fve32wdxqz5r", // guest key of a builder test entry (Two-Betrayal Strike)
	"g1lg0wqt27v8vf9c87kjhz3ttuufd7vk2vhhtq4k", // guest key of a builder test entry (Quarter Test)
	"g197l2du9radgv4mu4nv7ta7pxwv49vf3rkx92ze", // guest key of a builder test entry (Forgiving Copycat)
	"g1a2phhzttan0cp2ptg4q9hm93fqsjxa5wk3eq5m", // guest key of a builder test entry (Grudge Score)
	"g1tx7fcxhhgslhpqezqrmyye0hsw5hc95p7w7n05", // guest key of a builder test entry (Probe Apology Cycle)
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
	Marked  int64  // block a builder key marked it as the builder's test entry; 0 if never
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
	nextG   int // the game of that match being played (0 to Games-1)
	// cells[i] holds CellBytes per member j < i+1: the points i earned against
	// j over all games of their match (2 bytes) and the moves of those games
	// (2 bytes, 0 if not played).
	cells   [][]byte
	matches int // matches finished (all Games games)
	games   int // games played
	acc     string // running hash behind every seed; unexported, never shown
	stk     stuck  // what is recorded of the current match
)

func init() {
	h := runtime.ChainHeight()
	for k := 0; k < legends.Count; k++ {
		s := legends.Get(k)
		add(&member{ID: LegendPrefix + legends.Slug(k), Name: s.Name(), Legend: k + 1, Entered: h, strat: s})
	}
	acc = hash("noisy/league|" + strconv.FormatInt(h, 10) + "|" + strconv.FormatInt(time.Now().UnixNano(), 10))
}

func add(m *member) {
	pos[m.ID] = len(members)
	members = append(members, m)
	cells = append(cells, nil)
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

// Play plays the joining program's games, up to max of them, and returns
// how many games the queue still holds. Only a user may call it, directly.
// If the joining program has no seed yet, Play draws it and returns at once;
// its games can be played from the next block on.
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
			n := Len(m.seed, nextJ, done, nextG)
			a, b, _, _ := play(o.strat, m.strat, m.seed, nextJ, done, nextG, n, false)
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
	nextJ, nextG = 0, 0
	stk = stuck{since: h}
}

// record adds one game of i (the joiner) and j <= i to their match: i earned
// bi, j earned aj, over n moves.
func record(i, j int, aj, bi int64, n int) {
	if len(cells[i]) < CellBytes*(i+1) {
		c := make([]byte, CellBytes*(i+1))
		copy(c, cells[i])
		cells[i] = c
	}
	addCell(i, j, bi, n)
	if j != i {
		addCell(j, i, aj, n)
	}
	games++
	if nextG == Games-1 {
		matches++
	}
}

func addCell(i, j int, p int64, n int) {
	if len(cells[i]) < CellBytes*(j+1) {
		c := make([]byte, CellBytes*(j+1))
		copy(c, cells[i])
		cells[i] = c
	}
	q, m := cell(i, j)
	p += q
	n += m
	c := cells[i][CellBytes*j:]
	c[0], c[1], c[2], c[3] = byte(p>>8), byte(p), byte(n>>8), byte(n)
}

// advanceMatch moves to the joining program's next game, or ends its join.
func advanceMatch(h int64) {
	nextG++
	if nextG == Games {
		nextG = 0
		nextJ++
	}
	stk = stuck{since: h}
	if nextJ > done {
		finishJoin(h)
	}
}

// skipMatch moves past the rest of the current match (its opponent was benched).
func skipMatch(h int64) {
	nextG = Games - 1
	advanceMatch(h)
}

func finishJoin(h int64) {
	m := members[done]
	if m.Benched == 0 {
		m.Joined = h
	}
	done++
	nextJ, nextG = 0, 0
	stk = stuck{since: h}
}

// Left returns how many games the queue still holds: the joining program's
// remaining ones and all of every program waiting behind it.
func Left() int {
	n := 0
	for i := done; i < len(members); i++ {
		if members[i].Benched != 0 {
			continue
		}
		from := 0
		if i == done && members[i].Drawn != 0 {
			from = nextJ*Games + nextG
		}
		n += (i+1)*Games - from
	}
	return n
}

// play plays game g of members j (side 0) and i (side 1, the joiner) for n
// moves with i's seed. Each side moves on its own moves as played (mine) and on its
// opponent's moves as it perceived them (theirs: a move is flipped where
// misread says so). Points count the moves as played. It returns j's and i's
// points and, if rec, both sides' moves as played, in lower case where the
// opponent misread the move.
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
	return word(hash(seed + "|noise|" + strconv.Itoa(j) + "|" + strconv.Itoa(i) + "|" + strconv.Itoa(g) + "|" + strconv.Itoa(side)))
}

// misread reports whether the side whose sequence starts at base misreads
// its opponent's move t (0-based): the (t+1)-th output of SplitMix64 from
// base, mod 10,000, is below Noise.
func misread(base uint64, t int) bool {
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
	if c == 'D' || c == 'd' {
		return pd.D
	}
	return pd.C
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
	h, m, o := current()
	n := Len(m.seed, nextJ, done, nextG)
	if t <= len(stk.moves[0]) || t >= n {
		panic("Advance needs more moves than are recorded and fewer than the game has; play the rest with Play or Probe")
	}
	_, _, ma, mb := play(o.strat, m.strat, m.seed, nextJ, done, nextG, t, true)
	stk = stuck{since: h}
	stk.moves[0], stk.moves[1] = upper(ma), upper(mb)
	return t
}

// Probe runs one side of the current game alone (side 0: the older member,
// side 1: the joining program) on the recorded moves (its opponent's as it
// perceived them, with the game's misreads) and records its next move. When
// both sides' next moves are recorded they join the recorded moves; when the
// recorded moves reach the game's end, the game is scored from them. It
// returns how many moves are recorded.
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
	p := s.NewPlayer(Told, playerSeed(m.seed, nextJ, done, nextG, side))
	nb := noiseBase(m.seed, nextJ, done, nextG, side)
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
	c.next[side] = letters([]pd.Move{mv})[0]
	c.since = h
	if c.ok[0] && c.ok[1] {
		c.moves[0] = append(append([]byte{}, c.moves[0]...), c.next[0])
		c.moves[1] = append(append([]byte{}, c.moves[1]...), c.next[1])
		c.ok = [2]bool{}
	}
	stk = c
	n := Len(m.seed, nextJ, done, nextG)
	if len(stk.moves[0]) == n {
		a, b := scoreOf(stk.moves[0], stk.moves[1])
		record(done, nextJ, a, b, n)
		advanceMatch(h)
		return n
	}
	return len(stk.moves[0])
}

// Bench takes one side of the current game out of the league: side 0, the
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
		why = "did not make move " + strconv.Itoa(len(c.moves[0])+1) + " of game " + strconv.Itoa(nextG+1) + " of its match with " + m.Name + " (" + m.ID + ") within " + strconv.Itoa(BenchAfter) + " blocks of its opponent's"
	case side == 1 && c.ok[0] && !c.ok[1] && h >= c.since+BenchAfter:
		who = m
		why = "did not make move " + strconv.Itoa(len(c.moves[0])+1) + " of game " + strconv.Itoa(nextG+1) + " of its match with " + o.Name + " (" + o.ID + ") within " + strconv.Itoa(BenchAfter) + " blocks of its opponent's"
	case side == 1 && !c.ok[0] && !c.ok[1] && h >= c.since+2*BenchAfter:
		who = m
		why = "game " + strconv.Itoa(nextG+1) + " of its match with " + o.Name + " (" + o.ID + ") recorded nothing for " + strconv.Itoa(2*BenchAfter) + " blocks"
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
		skipMatch(h)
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

// upper turns play's lower-case letters (misread moves) into upper case.
func upper(b []byte) []byte {
	for k, c := range b {
		if c == 'c' || c == 'd' {
			b[k] = c - 'a' + 'A'
		}
	}
	return b
}

// ------------------------------------------------------------------ typed API

// Info is one member as other realms read it.
type Info struct {
	ID, Name, Author string
	Legend           int
	Ours             bool // entered from a key of this realm's builder, or marked by one as the builder's test entry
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
	if CellBytes*(j+1) > len(cells[i]) {
		return 0, 0
	}
	c := cells[i][CellBytes*j:]
	return int64(c[0])<<8 | int64(c[1]), int(c[2])<<8 | int(c[3])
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
	return m.Marked != 0 || builder(m.Author)
}

func builder(addr string) bool {
	for _, a := range builders {
		if addr == a {
			return true
		}
	}
	return false
}

// Mark labels entry id as a test entry of this realm's builder (Ours), for an
// entry the builder made from a key not in builders (a new guest key of the
// app, say). Only a builder key may call it, directly. It changes the label
// and nothing else.
func Mark(cur realm, id string) {
	prev := cur.Previous()
	if !prev.IsUserCall() || !builder(prev.Address().String()) {
		panic("only a key of this realm's builder may mark an entry as the builder's")
	}
	i, ok := pos[id]
	if !ok || members[i].Legend != 0 {
		panic("no such entry: " + id)
	}
	if members[i].Marked == 0 {
		members[i].Marked = runtime.ChainHeight()
	}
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
