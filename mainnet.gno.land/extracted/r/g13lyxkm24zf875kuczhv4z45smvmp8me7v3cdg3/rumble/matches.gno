package rumble

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/trails"
)

// MoveDeadline is how many blocks the bot to move has, in a stepped match,
// before its opponent can claim the win.
const MoveDeadline = 100

const (
	pageSize  = 64
	maxRecent = 10
)

// Match is one game between two bots. Finished matches are stored as one
// compact text record each (see pack), about 150 bytes, so a match costs
// little storage.
type Match struct {
	ID         int
	A, B       string
	Seed       uint64
	Moves      string // one letter per turn, see trails.EncodeMoves
	Result     int    // trails.Running, WinA, WinB or Draw
	How        string // "" normal end, "timeout" or "pending"
	EloA, EloB [2]int // rating before and after
	Height     int64
	Stepped    bool
}

// live holds the extra state of a stepped match while it runs.
type live struct {
	m        *Match
	pending  int // A's move for the current turn, or -1
	lastMove int64
}

type page struct{ recs []string }

var (
	pages   []*page  // match records in id order, pageSize per page
	running avl.Tree // stepped matches in progress: id -> *live
	total   int
)

// pack and unpack store a match as "a|b|seed|moves|result|how|ea0|ea1|eb0|eb1|height|stepped".
func pack(m *Match) string {
	st := "0"
	if m.Stepped {
		st = "1"
	}
	return strings.Join([]string{
		m.A, m.B, strconv.FormatUint(m.Seed, 36), m.Moves, strconv.Itoa(m.Result), m.How,
		strconv.Itoa(m.EloA[0]), strconv.Itoa(m.EloA[1]), strconv.Itoa(m.EloB[0]), strconv.Itoa(m.EloB[1]),
		strconv.FormatInt(m.Height, 10), st,
	}, "|")
}

func unpack(id int, rec string) *Match {
	f := strings.Split(rec, "|")
	if len(f) != 12 {
		panic("corrupt match record")
	}
	n := func(s string) int { v, _ := strconv.Atoi(s); return v }
	seed, _ := strconv.ParseUint(f[2], 36, 64)
	h, _ := strconv.ParseInt(f[10], 10, 64)
	return &Match{
		ID: id, A: f[0], B: f[1], Seed: seed, Moves: f[3], Result: n(f[4]), How: f[5],
		EloA: [2]int{n(f[6]), n(f[7])}, EloB: [2]int{n(f[8]), n(f[9])}, Height: h, Stepped: f[11] == "1",
	}
}

func store(m *Match) {
	rec := pack(m)
	if m.ID < total {
		pages[m.ID/pageSize].recs[m.ID%pageSize] = rec
		return
	}
	if total%pageSize == 0 {
		pages = append(pages, &page{})
	}
	p := pages[len(pages)-1]
	p.recs = append(p.recs, rec)
	total++
}

// GetMatch returns a match by id.
func GetMatch(id int) *Match {
	if v := running.Get(strconv.Itoa(id)); v != nil {
		return v.(*live).m
	}
	if id < 0 || id >= total {
		panic("there is no match #" + strconv.Itoa(id))
	}
	return unpack(id, pages[id/pageSize].recs[id%pageSize])
}

// MatchCount returns the number of matches played or in progress.
func MatchCount() int { return total }

func newMatch(a, b string, stepped bool) *Match {
	if a == b {
		panic("a bot can't play itself: pick two different bots")
	}
	ea, eb := mustBot(a), mustBot(b)
	h := runtime.ChainHeight()
	return &Match{
		ID:      total,
		A:       ea.Name,
		B:       eb.Name,
		Seed:    mix(uint64(h), uint64(total), a, b),
		Height:  h,
		Stepped: stepped,
	}
}

// mix derives a match seed (FNV-1a over the inputs), so each match gets a
// different map.
func mix(h, id uint64, a, b string) uint64 {
	x := uint64(14695981039346656037)
	feed := func(v uint64) {
		for i := 0; i < 8; i++ {
			x ^= v & 0xff
			x *= 1099511628211
			v >>= 8
		}
	}
	feed(h)
	feed(id)
	for _, s := range []string{a, "|", b} {
		for i := 0; i < len(s); i++ {
			x ^= uint64(s[i])
			x *= 1099511628211
		}
	}
	return x
}

// Play runs a whole rated match between bots a and b in this transaction and
// returns its id. If either bot panics or runs out of gas, the transaction
// fails and nothing is recorded; such a bot can still be beaten through a
// stepped match (Start, Step, Claim).
//
// Play must be called directly from a wallet. The map seed is known before
// the match, so a realm in between could play the match in advance and only
// go ahead when its bot wins.
func Play(cur realm, a, b string) int {
	if !cur.Previous().IsUser() {
		panic("call Play directly from your wallet, not through another realm")
	}
	m := newMatch(a, b, false)
	ea, eb := mustBot(a), mustBot(b)
	g := trails.NewGame(m.Seed)
	for !g.Over() {
		da := ea.Bot.Move(g.ViewFor(0))
		db := eb.Bot.Move(g.ViewFor(1))
		g.Apply(da, db)
		m.Moves = trails.EncodeMoves(m.Moves, da, db)
	}
	finish(m, g)
	store(m)
	return m.ID
}

// Start opens a stepped match between a and b and returns its id. Only the
// owner of one of the two bots can start one, and must call Start directly
// (a call or a run), so that no realm in between can start one in their name.
// At least one bot must be a coded bot: no-code bots can't crash, so two of
// them play with Play. Anyone can then advance the match with Step. The
// arena makes every no-code bot's move itself, straight away, so the bot
// waiting to move is always a coded bot. If it can't move (its Step
// transaction keeps failing because it panics or burns too much gas), its
// opponent wins with Claim once MoveDeadline blocks have passed.
func Start(cur realm, a, b string) int {
	who := cur.Previous().Address()
	if mustBot(a).Owner != who && mustBot(b).Owner != who {
		panic("only the owner of one of the two bots can start a stepped match")
	}
	if !canFail(a) && !canFail(b) {
		panic("stepped matches are for coded bots, which can crash or stall. Two no-code bots can't: use Play")
	}
	m := newMatch(a, b, true)
	m.How = "pending"
	l := &live{m: m, pending: -1, lastMove: m.Height}
	running.Set(strconv.Itoa(m.ID), l)
	store(m)
	settle(l, trails.NewGame(m.Seed), m.Height)
	chain.Emit("MatchStarted", "id", strconv.Itoa(m.ID), "a", a, "b", b)
	return m.ID
}

// canFail reports whether a bot runs its own code, and so might panic or
// burn gas. No-code bots run the arena's tested strategy and can't.
func canFail(name string) bool {
	k := mustBot(name).Kind
	return k == KindCode || k == KindTest
}

func mustLive(id int) *live {
	v := running.Get(strconv.Itoa(id))
	if v == nil {
		panic("match #" + strconv.Itoa(id) + " is not a stepped match in progress")
	}
	return v.(*live)
}

// Step makes the next bot move in a stepped match: A's move, then B's move,
// which completes the turn. Moves of no-code bots are made in the same
// transaction, so each Step runs exactly one coded bot. It returns the match
// status in words.
func Step(cur realm, id int) string {
	l := mustLive(id)
	m := l.m
	g := trails.Replay(m.Seed, m.Moves, -1)
	if l.pending < 0 {
		l.pending = int(mustBot(m.A).Bot.Move(g.ViewFor(0)))
	} else {
		completeTurn(l, g)
	}
	return settle(l, g, runtime.ChainHeight())
}

// completeTurn plays B's move against A's pending move.
func completeTurn(l *live, g *trails.Game) {
	m := l.m
	da := trails.Dir(l.pending)
	db := mustBot(m.B).Bot.Move(g.ViewFor(1))
	g.Apply(da, db)
	m.Moves = trails.EncodeMoves(m.Moves, da, db)
	l.pending = -1
}

// settle runs after a move lands. It makes any moves that belong to no-code
// bots, so that the bot left to move is a coded bot and a timeout can only
// ever be that bot's fault, then stores the match or finishes it.
func settle(l *live, g *trails.Game, h int64) string {
	m := l.m
	l.lastMove = h
	for !g.Over() {
		if l.pending < 0 {
			if canFail(m.A) {
				break
			}
			l.pending = int(mustBot(m.A).Bot.Move(g.ViewFor(0)))
		}
		if canFail(m.B) {
			break
		}
		completeTurn(l, g)
	}
	if g.Over() {
		m.How = ""
		finish(m, g)
		running.Remove(strconv.Itoa(m.ID))
		store(m)
		return outcome(m)
	}
	store(m)
	if l.pending >= 0 {
		return m.A + " has moved, " + m.B + " to move"
	}
	return "turn " + strconv.Itoa(g.Turn) + " played, " + m.A + " to move"
}

// Claim ends a stepped match whose bot to move has missed the deadline. The
// other bot wins.
func Claim(cur realm, id int) string {
	l := mustLive(id)
	m := l.m
	left := MoveDeadline - (runtime.ChainHeight() - l.lastMove)
	if left >= 0 {
		panic("the bot to move still has " + strconv.FormatInt(left+1, 10) + " blocks to make its move")
	}
	g := trails.Replay(m.Seed, m.Moves, -1)
	if l.pending >= 0 {
		g.Result = trails.WinA // B is stuck
	} else {
		g.Result = trails.WinB // A is stuck
	}
	m.How = "timeout"
	finish(m, g)
	running.Remove(strconv.Itoa(id))
	store(m)
	return outcome(m)
}

// Waiting returns who must move in a stepped match, and the blocks left.
func waiting(m *Match) (string, int64) {
	v := running.Get(strconv.Itoa(m.ID))
	if v == nil {
		return "", 0
	}
	l := v.(*live)
	who := m.A
	if l.pending >= 0 {
		who = m.B
	}
	return who, MoveDeadline - (runtime.ChainHeight() - l.lastMove)
}

func finish(m *Match, g *trails.Game) {
	ea, eb := mustBot(m.A), mustBot(m.B)
	m.Result = g.Result
	score := 1
	switch g.Result {
	case trails.WinA:
		score = 2
	case trails.WinB:
		score = 0
	}
	m.EloA[0], m.EloB[0] = ea.Elo, eb.Elo
	ea.Elo, eb.Elo = trails.Elo(ea.Elo, eb.Elo, score)
	m.EloA[1], m.EloB[1] = ea.Elo, eb.Elo
	record(ea, eb, score, g, m)
	record(eb, ea, 2-score, g, m)
	chain.Emit("MatchFinished", "id", strconv.Itoa(m.ID), "a", m.A, "b", m.B, "result", outcome(m))
}

// record updates one bot's record, points and badges. score: 2 win, 1 draw, 0 loss.
func record(e, opp *Entry, score int, g *trails.Game, m *Match) {
	switch score {
	case 2:
		e.Wins++
		e.Streak++
		e.Points += PointsWin
		earn(e, BadgeFirstWin)
		if oppRank(opp) <= 3 {
			earn(e, BadgeTopThree)
		}
		if m.EloA[0]-m.EloB[0] >= 100 && e.Name == m.B || m.EloB[0]-m.EloA[0] >= 100 && e.Name == m.A {
			earn(e, BadgeGiantSlayer)
		}
		if e.Streak >= 5 {
			earn(e, BadgeStreak)
		}
		if e.Wins >= 10 {
			earn(e, BadgeVeteran)
		}
		creditAncestor(e)
	case 1:
		e.Draw++
		e.Streak = 0
		e.Points += PointsDraw
	default:
		e.Losses++
		e.Streak = 0
	}
	if g.Turn >= trails.MaxTurns && score >= 1 {
		earn(e, BadgeDistance)
	}
	if e.Elo > e.Best {
		e.Best = e.Elo
	}
	e.Recent = append(e.Recent, m.ID)
	if len(e.Recent) > maxRecent {
		e.Recent = e.Recent[len(e.Recent)-maxRecent:]
	}
}

func outcome(m *Match) string {
	if m.How == "pending" {
		return "in progress"
	}
	s := "draw"
	switch m.Result {
	case trails.WinA:
		s = m.A + " wins"
	case trails.WinB:
		s = m.B + " wins"
	}
	if m.How == "timeout" {
		loser := m.A
		if m.Result == trails.WinA {
			loser = m.B
		}
		return s + " (" + loser + " timed out)"
	}
	return s + " after " + strconv.Itoa(len(m.Moves)) + " turns"
}
