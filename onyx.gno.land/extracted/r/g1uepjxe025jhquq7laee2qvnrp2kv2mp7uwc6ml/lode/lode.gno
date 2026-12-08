// Package lode is Lantern & Lode, a daily cave puzzle that lives entirely on gno.land.
//
// Every UTC day brings a new 9x9 cave, the same for everyone. Guide your gnome
// from the lantern on the left wall to the ladder on the right: collect gems,
// dig out the buried geode, refill your lantern from oil flasks, and climb out
// before the oil runs dry. Plan a route, send it in one transaction, and the
// realm replays it, scores it and ranks it on the day's board.
package lode

import (
	"chain"
	"chain/runtime"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Entry is one player's best run of a day.
type Entry struct {
	Player   address
	Score    int
	Treasure int
	Oil      int
	RunID    int
	Height   int64 // block height of the run, earlier wins a tie
	Attempts int
}

// Run is one submitted route.
type Run struct {
	ID       int
	Day      int
	Player   address
	Route    string
	Status   string
	Score    int
	Treasure int
	Oil      int
	Height   int64
}

// Player is everything a gnome has done.
type Player struct {
	Addr       address
	Runs       int
	Escapes    int
	LanternOut int
	Best       int
	DaysPlayed int
	LastDay    int
	Streak     int
	BestStreak int
}

var (
	runs    = avl.NewTree() // run id (zero-padded) -> *Run
	boards  = avl.NewTree() // day (zero-padded) -> *avl.Tree of address -> *Entry
	players = avl.NewTree() // address -> *Player
	nextRun = 1
)

// Today is the current day number (UTC days since 1970-01-01), from block time.
func Today() int { return int(time.Now().Unix() / 86400) }

// TodayCave is today's cave as an 81-character string, row by row from the top.
func TodayCave() string { return Cave(Today()) }

// Submit plays `route` (letters U, D, L, R) through today's cave and records it.
// A route that breaks the rules is refused; running out of oil counts as a run
// with no score. Returns the score.
func Submit(cur realm, route string) int {
	caller := cur.Previous().Address()
	route = strings.ToUpper(strings.TrimSpace(route))
	day := Today()
	res, err := Simulate(Cave(day), route)
	if err != "" {
		panic(err)
	}
	height := runtime.ChainHeight()

	r := &Run{ID: nextRun, Day: day, Player: caller, Route: route, Status: res.Status,
		Score: res.Score, Treasure: res.Treasure, Oil: res.Oil, Height: height}
	nextRun++
	runs.Set(pad(r.ID), r)

	// The day's board keeps each player's best run.
	board, ok := boards.Get(pad(day)).(*avl.Tree)
	if !ok {
		board = avl.NewTree()
		boards.Set(pad(day), board)
	}
	key := string(caller)
	if e, ok := board.Get(key).(*Entry); ok {
		e.Attempts++
		if res.Score > e.Score {
			e.Score, e.Treasure, e.Oil, e.RunID, e.Height = res.Score, res.Treasure, res.Oil, r.ID, height
		}
	} else {
		board.Set(key, &Entry{Player: caller, Score: res.Score, Treasure: res.Treasure, Oil: res.Oil,
			RunID: r.ID, Height: height, Attempts: 1})
	}

	// Player record and daily streak.
	p, ok := players.Get(key).(*Player)
	if !ok {
		p = &Player{Addr: caller}
		players.Set(key, p)
	}
	p.Runs++
	if res.Status == Escaped {
		p.Escapes++
	} else {
		p.LanternOut++
	}
	if res.Score > p.Best {
		p.Best = res.Score
	}
	if p.LastDay != day {
		p.DaysPlayed++
		if p.LastDay == day-1 {
			p.Streak++
		} else {
			p.Streak = 1
		}
		p.LastDay = day
		if p.Streak > p.BestStreak {
			p.BestStreak = p.Streak
		}
	}

	chain.Emit("Run", "id", itoa(r.ID), "day", itoa(day), "player", key,
		"status", res.Status, "score", itoa(res.Score))
	return res.Score
}

// Board returns day `day`'s entries, best first (ties: earlier block first).
func Board(day int) []*Entry {
	board, ok := boards.Get(pad(day)).(*avl.Tree)
	if !ok {
		return nil
	}
	var out []*Entry
	board.Iterate("", "", func(_ string, val any) bool {
		out = append(out, val.(*Entry))
		return false
	})
	// insertion sort: boards are small
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && better(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func better(a, b *Entry) bool {
	if a.Score != b.Score {
		return a.Score > b.Score
	}
	if a.Height != b.Height {
		return a.Height < b.Height
	}
	return a.RunID < b.RunID
}

// GetRun returns run `id`, or nil.
func GetRun(id int) *Run {
	r, _ := runs.Get(pad(id)).(*Run)
	return r
}

// GetPlayer returns a player's record, or nil.
func GetPlayer(addr address) *Player {
	p, _ := players.Get(string(addr)).(*Player)
	return p
}

// Totals: runs ever submitted and players ever seen.
func Totals() (int, int) { return nextRun - 1, players.Size() }

func pad(n int) string {
	s := itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var b []byte
	for n > 0 {
		b = append([]byte{byte('0' + n%10)}, b...)
		n /= 10
	}
	if neg {
		return "-" + string(b)
	}
	return string(b)
}

// ---- read-only JSON for the web app (query with vm/qeval) ----

// StateJSON: today's day number, its cave and the totals.
func StateJSON() string {
	runsN, playersN := Totals()
	day := Today()
	return `{"day":` + itoa(day) + `,"cave":"` + Cave(day) + `","runs":` + itoa(runsN) + `,"players":` + itoa(playersN) + `}`
}

// BoardJSON: day `day`'s board, best first, at most 50 entries.
func BoardJSON(day int) string {
	var b strings.Builder
	b.WriteString("[")
	for i, e := range Board(day) {
		if i >= 50 {
			break
		}
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"player":"` + string(e.Player) + `","score":` + itoa(e.Score) + `,"treasure":` + itoa(e.Treasure) +
			`,"oil":` + itoa(e.Oil) + `,"run":` + itoa(e.RunID) + `,"tries":` + itoa(e.Attempts) + `}`)
	}
	b.WriteString("]")
	return b.String()
}

// PlayerJSON: one gnome's record, or "null".
func PlayerJSON(addr address) string {
	p := GetPlayer(addr)
	if p == nil {
		return "null"
	}
	streak := p.Streak
	if p.LastDay < Today()-1 {
		streak = 0
	}
	return `{"runs":` + itoa(p.Runs) + `,"escapes":` + itoa(p.Escapes) + `,"lanternOut":` + itoa(p.LanternOut) +
		`,"best":` + itoa(p.Best) + `,"days":` + itoa(p.DaysPlayed) + `,"streak":` + itoa(streak) + `,"bestStreak":` + itoa(p.BestStreak) + `}`
}
