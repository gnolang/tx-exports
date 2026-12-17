package redknock

import (
	"gno.land/p/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/board/v0"
	"gno.land/p/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/engine/v0"
	"gno.land/p/nt/avl/v0"
)

// The realm's storage. Only this file reads or writes these trees
// (conventions 8.2). All are bounded: days by board.KeepDays boards of
// board.TopN runs, players by one small record per address, and runs
// waiting for their second part by MaxWaiting. Realm spec 4.3 and 4.12.
var (
	days    avl.Tree // board.DayKey(day) -> *board.Day
	players avl.Tree // address text -> *board.Player
	waiting avl.Tree // address text -> *waitingRun
	expiry  avl.Tree // waitKey(day, address) -> address, so expired runs are found in day order
)

// MaxWaiting is how many runs may wait for their second part at once. One
// per player; a full list refuses new first parts until some finish, are
// cancelled or expire. Realm spec 4.12.
const MaxWaiting = 256

// waitingRun is a run whose first part has been checked. Check holds the
// game state after the first part; its fields are the engine's and cannot
// be changed from here. Realm spec 4.12.
type waitingRun struct {
	Day     int
	Tape    string
	Claimed int
	Height  int64 // block of the first part
	Check   *engine.Check
}

func waitKey(day int, addr string) string { return board.DayKey(day) + "/" + addr }

func waitingFor(addr string) *waitingRun {
	w, _ := waiting.Get(addr).(*waitingRun)
	return w
}

func waitingCount() int { return waiting.Size() }

// keepWaiting stores a run's first part, replacing the player's earlier one.
func keepWaiting(addr string, w *waitingRun) {
	dropWaiting(addr)
	waiting.Set(addr, w)
	expiry.Set(waitKey(w.Day, addr), addr)
}

// dropWaiting removes the player's waiting run and reports whether there was one.
func dropWaiting(addr string) bool {
	w := waitingFor(addr)
	if w == nil {
		return false
	}
	waiting.Remove(addr)
	expiry.Remove(waitKey(w.Day, addr))
	return true
}

// expireWaiting removes waiting runs whose day has closed, oldest first, at
// most board.MaxEvict per call so one call's gas stays bounded. Keys sort in
// day order, so the walk stops at the first run that can still finish.
func expireWaiting(today int) int {
	var old [board.MaxEvict]string
	n := 0
	expiry.Iterate("", "", func(key string, v any) bool {
		if board.Open(board.KeyDay(key[:6]), today) {
			return true
		}
		old[n] = v.(string)
		n++
		return n == board.MaxEvict
	})
	for i := 0; i < n; i++ {
		dropWaiting(old[i])
	}
	return n
}

func dayBoard(day int) *board.Day {
	d, _ := days.Get(board.DayKey(day)).(*board.Day)
	return d
}

func playerRecord(addr string) *board.Player {
	p, _ := players.Get(addr).(*board.Player)
	return p
}

// entryAt returns a copy of a stored entry, never a pointer into storage.
func entryAt(day, rank int) (board.Entry, bool) {
	d := dayBoard(day)
	if d == nil {
		return board.Entry{}, false
	}
	return d.At(rank)
}

// rankOfTape is the rank of this player's run with exactly this tape, or 0.
func rankOfTape(day int, player, tape string) int {
	d := dayBoard(day)
	if d == nil {
		return 0
	}
	return d.HasTape(player, tape)
}

// recordRun counts a run that replayed, ranked or not.
func recordRun(player string, day, score int) {
	p := playerRecord(player)
	if p == nil {
		p = &board.Player{}
		players.Set(player, p)
	}
	p.Record(day, score)
}

// placeRun puts a run on its day's list and returns its rank, or 0. A day's
// board is created by its first run, which always places.
func placeRun(day int, e board.Entry) int {
	d := dayBoard(day)
	if d == nil {
		d = &board.Day{Day: day}
		days.Set(board.DayKey(day), d)
	}
	rank, _ := d.Insert(e)
	return rank
}

// evictOld removes boards that are no longer kept, oldest first, at most
// board.MaxEvict per call so one call's gas stays bounded. Keys sort in day
// order, so the walk stops at the first kept board.
func evictOld(today int) int {
	var old [board.MaxEvict]string
	n := 0
	days.Iterate("", "", func(key string, _ any) bool {
		if board.Kept(board.KeyDay(key), today) {
			return true
		}
		old[n] = key
		n++
		return n == board.MaxEvict
	})
	for i := 0; i < n; i++ {
		days.Remove(old[i])
	}
	return n
}

// recentDays lists the player's ranks on the kept days, newest first.
func recentDays(player string) []board.DayRank {
	var out []board.DayRank
	days.ReverseIterate("", "", func(_ string, v any) bool {
		d := v.(*board.Day)
		if r := d.RankOf(player); r > 0 {
			out = append(out, board.DayRank{Day: d.Day, Rank: r, Score: d.Runs[r-1].Score})
		}
		return len(out) == board.KeepDays
	})
	return out
}
