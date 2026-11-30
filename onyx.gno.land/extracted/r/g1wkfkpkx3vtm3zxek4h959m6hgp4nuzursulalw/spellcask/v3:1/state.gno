package spellcask

import (
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/hive/v1"
)

var (
	launchDay int      // unix day of puzzle #1, set in init from block time
	days      avl.Tree // zero-padded day index -> *dayBoard
	players   avl.Tree // address -> *player
)

func init() {
	launchDay = unixDay()
}

// dayBoard is one day's puzzle and everything players did on it.
type dayBoard struct {
	Day     int
	Puzzle  hive.Puzzle
	entries avl.Tree // address -> *entry
	board   avl.Tree // leaderboard key (inverted score + seq) -> address
	seq     int
}

// entry is one player's progress on one day.
type entry struct {
	Words    []string // found, in order
	Score    int
	Pangrams int
	boardKey string
}

// player is a player's history across days.
type player struct {
	Streak, BestStreak, DaysPlayed, LastDay, Total int
}

func unixDay() int { return int(time.Now().Unix() / 86400) }

// today is the day index of the current block, 0 on launch day.
func today() int { return unixDay() - launchDay }

func dayKey(day int) string { return ufmt.Sprintf("%06d", day) }

// boardOf returns day's board, or nil if nobody played that day.
func boardOf(day int) *dayBoard {
	b, _ := days.Get(dayKey(day)).(*dayBoard)
	return b
}

// viewBoard returns day's board for reading. When nobody has played yet it is
// an empty board that is not stored, so Render never writes state.
func viewBoard(day int) *dayBoard {
	if b := boardOf(day); b != nil {
		return b
	}
	return &dayBoard{Day: day, Puzzle: hive.ForDay(day)}
}

// boardFor returns day's board, storing it on the first play of the day.
func boardFor(day int) *dayBoard {
	b := viewBoard(day)
	if boardOf(day) == nil {
		days.Set(dayKey(day), b)
	}
	return b
}

func (b *dayBoard) entryOf(who address) *entry {
	e, _ := b.entries.Get(who.String()).(*entry)
	return e
}

func (e *entry) found(w string) bool {
	for _, f := range e.Words {
		if f == w {
			return true
		}
	}
	return false
}

// add records a scored word.
func (e *entry) add(w string, points int, pangram bool) {
	e.Words = append(e.Words, w)
	e.Score += points
	if pangram {
		e.Pangrams++
	}
}

// save stores e for who and moves them to the position their score earns.
// Board keys sort by score descending, then by who reached the score first.
func (b *dayBoard) save(who address, e *entry) {
	if e.boardKey != "" {
		b.board.Remove(e.boardKey)
	}
	b.seq++
	e.boardKey = ufmt.Sprintf("%06d%08d", 999999-e.Score, b.seq)
	b.board.Set(e.boardKey, who)
	b.entries.Set(who.String(), e)
}

// top calls f for the n best entries, best first, with their 1-based place.
func (b *dayBoard) top(n int, f func(place int, who address, e *entry)) {
	place := 0
	b.board.IterateByOffset(0, n, func(_ string, v any) bool {
		place++
		who := v.(address)
		f(place, who, b.entryOf(who))
		return false
	})
}

func playerOf(who address) *player {
	p, _ := players.Get(who.String()).(*player)
	return p
}

// played records points scored on day. firstToday marks the player's first
// scoring play of the day, which is when the streak moves.
func playedOn(who address, day, points int, firstToday bool) {
	p := playerOf(who)
	if p == nil {
		p = &player{}
		players.Set(who.String(), p)
	}
	if firstToday {
		if p.DaysPlayed > 0 && p.LastDay == day-1 {
			p.Streak++
		} else {
			p.Streak = 1
		}
		if p.Streak > p.BestStreak {
			p.BestStreak = p.Streak
		}
		p.DaysPlayed++
		p.LastDay = day
	}
	p.Total += points
}

// streakOn is the streak a player still holds on day: it lapses once a
// whole day passes without a scoring play.
func (p *player) streakOn(day int) int {
	if p.LastDay >= day-1 {
		return p.Streak
	}
	return 0
}
