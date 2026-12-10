package balablu

// Reputation, seasons and the daily bonus: the reasons to come back.

import (
	"strconv"
	"time"
)

// Stats is a player's long-term record.
type Stats struct {
	Settled     int   // settled claims where they held a side
	Correct     int   // ... and their bigger side won
	Profit      int64 // realized profit, all time
	RulingsWon  int   // challenges and objections on the winning side
	RulingsLost int
	Sources     int // evidence links added
	Proposed    int // claims proposed
	Streak      int // daily bonus streak, in days
	LastDaily   int64
	BestStreak  int
}

var (
	stats   = map[address]*Stats{}
	seasons = map[string]map[address]int64{} // "2026-12" -> player -> realized profit that month
)

func statsOf(a address) *Stats {
	s := stats[a]
	if s == nil {
		s = &Stats{}
		stats[a] = s
	}
	return s
}

// seasonOf names the month a unix time falls in, e.g. "2026-12".
func seasonOf(now int64) string {
	t := time.Unix(now, 0).UTC()
	m := int(t.Month())
	ms := strconv.Itoa(m)
	if m < 10 {
		ms = "0" + ms
	}
	return strconv.Itoa(t.Year()) + "-" + ms
}

func addProfit(a address, pnl int64, now int64) {
	statsOf(a).Profit += pnl
	key := seasonOf(now)
	s := seasons[key]
	if s == nil {
		s = map[address]int64{}
		seasons[key] = s
	}
	s[a] += pnl
}

// TruthScore is the share of settled claims a player called right, in percent,
// shrunk toward 50 while they have few results (so 1 of 1 is not 100%).
func TruthScore(st *Stats) int64 {
	if st == nil {
		return 50
	}
	// add 5 imaginary results at 50% before dividing
	return (int64(st.Correct)*100 + 250) / int64(st.Settled+5)
}

// daily pays a bonus once per UTC day: 100 points, plus 10 for each day of the
// current streak (up to +100).
func daily(who address, now int64) (int64, string) {
	if !joined[who] {
		return 0, "join first"
	}
	st := statsOf(who)
	day := now / 86400
	last := st.LastDaily / 86400
	if st.LastDaily != 0 && day == last {
		return 0, "you already took today's bonus; come back tomorrow"
	}
	if st.LastDaily != 0 && day == last+1 {
		st.Streak++
	} else {
		st.Streak = 1
	}
	if st.Streak > st.BestStreak {
		st.BestStreak = st.Streak
	}
	st.LastDaily = now
	extra := int64(st.Streak-1) * 10
	if extra > 100 {
		extra = 100
	}
	bonus := 100 + extra
	balances[who] += bonus
	return bonus, ""
}

// joinCouncil lets a proven predictor take a council seat on merit: at least
// 10 settled calls and a truth score of 70 or more, with a wallet.
func joinCouncil(who address) string {
	if isGuest(who) {
		return "council seats need a wallet"
	}
	st := stats[who]
	if st == nil || st.Settled < 10 {
		return "you need at least 10 settled calls to join the council"
	}
	if TruthScore(st) < 70 {
		return "you need a truth score of 70 or more to join the council"
	}
	if council[who] {
		return "already on the council"
	}
	if len(councilList) >= MaxCouncil {
		return "the council is full"
	}
	council[who] = true
	councilList = append(councilList, who)
	return ""
}
