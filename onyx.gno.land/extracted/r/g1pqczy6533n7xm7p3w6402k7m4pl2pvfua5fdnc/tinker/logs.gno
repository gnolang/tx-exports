package tinker

import (
	"chain"
	"chain/runtime"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// PostLog posts the caller's log for today. One log per UTC day, and you must
// be in a squad. Streaks count on post.
func PostLog(cur realm, text string) seqid.ID {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUser)
	}
	caller := prev.Address()
	l := newLog(caller, text)
	chain.Emit("LogPosted",
		"log", l.ID.String(),
		"author", caller.String(),
		"squad", l.SquadID.String(),
		"verified", "false",
	)
	return l.ID
}

// newLog validates and stores a log, then updates streaks. Shared by PostLog
// and PostVerifiedLog.
func newLog(caller address, text string) *Log {
	text = mustValidText(text)

	b, ok := getBuilder(caller)
	if !ok || b.SquadID == 0 {
		panic(ErrNotInSquad)
	}
	s := mustGetSquad(b.SquadID)

	day := today()
	dk := dayKey(caller, day)
	if logByDay.Has(dk) {
		panic(ErrAlreadyLogged)
	}

	id := logIDs.Next()
	l := &Log{
		ID:         id,
		Author:     caller,
		SquadID:    s.ID,
		Day:        day,
		Text:       text,
		Confirmers: avl.NewTree(),
		Reactions:  avl.NewTree(),
		Height:     runtime.ChainHeight(),
	}
	logs.Set(idKey(id), l)
	logByDay.Set(dk, id)
	squadFeed.Set(idKey(s.ID)+":"+idKey(id), id)
	userLogs.Set(caller.String()+":"+idKey(id), id)

	// Personal streak.
	if b.LastLogDay == day-1 && b.Streak > 0 {
		b.Streak++
	} else {
		b.Streak = 1
	}
	if b.Streak > b.BestStreak {
		b.BestStreak = b.Streak
	}
	b.LastLogDay = day

	updateSquadDay(s, day)
	return l
}

// updateSquadDay raises the shared streak the first time every current member
// has logged on day. It is checked on every post, leave and kick, so a squad
// whose last quiet member leaves still gets its full day.
func updateSquadDay(s *Squad, day int64) {
	if len(s.Members) == 0 || s.LastFullDay == day {
		return
	}
	for _, m := range s.Members {
		if !logByDay.Has(dayKey(m, day)) {
			return
		}
	}
	if s.LastFullDay == day-1 && s.Streak > 0 {
		s.Streak++
	} else {
		s.Streak = 1
	}
	if s.Streak > s.BestStreak {
		s.BestStreak = s.Streak
	}
	s.LastFullDay = day
	chain.Emit("SquadFullDay", "squad", s.ID.String(), "streak", itoa64(int64(s.Streak)))
}

// mustValidText trims the text and checks its length and characters.
func mustValidText(text string) string {
	text = strings.TrimSpace(text)
	n := utf8.RuneCountInString(text)
	if n < 1 || n > MaxTextLen {
		panic(ErrBadText)
	}
	if hasControlChars(text, true) {
		panic(ErrBadChars)
	}
	return text
}

// hasControlChars reports control characters, allowing \n when allowNewline.
func hasControlChars(s string, allowNewline bool) bool {
	for _, r := range s {
		if r == '\n' && allowNewline {
			continue
		}
		if r < 0x20 || r == 0x7f {
			return true
		}
	}
	return false
}
