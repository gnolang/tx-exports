package spellcask

import (
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

var (
	launchDay int      // unix day of puzzle #1, set in init from block time
	days      avl.Tree // zero-padded day index -> *dayBoard
	players   avl.Tree // address -> *player
)

func init() {
	launchDay = unixDay()
}

// boardSize is how many places a day board keeps.
const boardSize = 10

// dayBoard is what players did on one day. The puzzle is not stored:
// hive.ForDay recomputes it from the day index. Its size does not grow with
// the number of players, so rendering it stays cheap.
type dayBoard struct {
	players int     // players who scored this day
	finders int     // players who found at least one pangram
	top     []row   // best boardSize players: score descending, then first to reach it
	firsts  []first // first finder of each pangram, in the order they were found
}

type row struct {
	who             address
	score, pangrams int
}

type first struct {
	word string
	who  address
}

// entry is one player's progress on one day.
type entry struct {
	words    string // found words, space separated, in the order found
	score    int
	pangrams int
}

// player is a player's history. It exists from their first scoring play, so
// last always names a day they played. Only that day's progress is kept, so
// a player costs one record however many days they play. The progress fields
// are flat because a nested struct is stored as its own object (~500 bytes).
type player struct {
	streak, best, played int
	last                 int // day index of the last scoring play
	words                string
	score, pangrams      int
}

func unixDay() int { return int(time.Now().Unix() / 86400) }

// today is the day index of the current block, 0 on launch day.
func today() int { return unixDay() - launchDay }

func dayKey(day int) string { return ufmt.Sprintf("%06d", day) }

// boardOf returns day's board, or nil if nobody scored that day.
func boardOf(day int) *dayBoard {
	b, _ := days.Get(dayKey(day)).(*dayBoard)
	return b
}

// viewBoard returns day's board for reading. When nobody has scored it is
// an empty board that is not stored, so Render never writes state.
func viewBoard(day int) *dayBoard {
	if b := boardOf(day); b != nil {
		return b
	}
	return &dayBoard{}
}

// entryOf returns who's progress on day, or nil if they have not scored that day.
func entryOf(who address, day int) *entry {
	p := playerOf(who)
	if p == nil || p.last != day {
		return nil
	}
	return &entry{p.words, p.score, p.pangrams}
}

func (e *entry) has(w string) bool {
	return strings.Contains(" "+e.words+" ", " "+w+" ")
}

// count is the number of words found.
func (e *entry) count() int {
	if e.words == "" {
		return 0
	}
	return strings.Count(e.words, " ") + 1
}

func (e *entry) add(w string, points int, pangram bool) {
	if e.words != "" {
		e.words += " "
	}
	e.words += w
	e.score += points
	if pangram {
		e.pangrams++
	}
}

// record saves a scoring move by who on day: e is who's progress after the
// move, and pangrams lists the pangrams the move found.
func record(who address, day int, e entry, pangrams []string) {
	p := playerOf(who)
	firstToday := p == nil || p.last != day
	newFinder := e.pangrams > 0 && (firstToday || p.pangrams == 0)
	switch {
	case p == nil:
		p = &player{streak: 1}
		players.Set(who.String(), p)
	case !firstToday:
	case p.last == day-1:
		p.streak++
	default:
		p.streak = 1
	}
	if firstToday {
		p.played++
		if p.streak > p.best {
			p.best = p.streak
		}
	}
	p.last, p.words, p.score, p.pangrams = day, e.words, e.score, e.pangrams

	b := boardOf(day)
	if b == nil {
		b = &dayBoard{}
		days.Set(dayKey(day), b)
	}
	if firstToday {
		b.players++
	}
	if newFinder {
		b.finders++
	}
	for _, w := range pangrams {
		if !b.hasFirst(w) {
			b.firsts = append(b.firsts, first{w, who})
		}
	}
	b.place(row{who, e.score, e.pangrams})
}

func (b *dayBoard) hasFirst(word string) bool {
	for _, f := range b.firsts {
		if f.word == word {
			return true
		}
	}
	return false
}

// place moves r.who to the row their new score earns. Scores only grow, so
// a player who falls off the end returns only by beating the last row, and the
// kept rows are always the true top boardSize.
func (b *dayBoard) place(r row) {
	i := 0
	for i < len(b.top) && b.top[i].who != r.who {
		i++
	}
	if i == len(b.top) {
		if len(b.top) == boardSize && r.score <= b.top[boardSize-1].score {
			return
		}
		b.top = append(b.top, r)
	}
	b.top[i] = r
	// A tie keeps whoever reached the score first ahead.
	for ; i > 0 && b.top[i-1].score < r.score; i-- {
		b.top[i], b.top[i-1] = b.top[i-1], b.top[i]
	}
	if len(b.top) > boardSize {
		b.top = b.top[:boardSize]
	}
}

// rows calls f for each kept row, best first. Equal scores share a place.
func (b *dayBoard) rows(f func(place int, r row)) {
	place := 0
	for i, r := range b.top {
		if i == 0 || r.score != b.top[i-1].score {
			place = i + 1
		}
		f(place, r)
	}
}

func playerOf(who address) *player {
	p, _ := players.Get(who.String()).(*player)
	return p
}

// streakOn is the streak a player still holds on day: it stays alive until a
// whole day passes without a scoring play.
func (p *player) streakOn(day int) int {
	if p.last >= day-1 {
		return p.streak
	}
	return 0
}
