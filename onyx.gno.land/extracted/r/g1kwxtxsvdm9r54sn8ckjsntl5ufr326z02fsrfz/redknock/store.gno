package redknock

import (
	"gno.land/p/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/board/v0"
	"gno.land/p/nt/avl/v0"
)

// The realm's storage. Only this file reads or writes these two trees
// (conventions 8.2). Both are bounded: days by board.KeepDays boards of
// board.TopN runs, players by one small record per address. Realm spec 4.3.
var (
	days    avl.Tree // board.DayKey(day) -> *board.Day
	players avl.Tree // address text -> *board.Player
)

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
