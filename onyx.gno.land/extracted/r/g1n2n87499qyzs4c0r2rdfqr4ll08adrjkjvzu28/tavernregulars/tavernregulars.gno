// Package tavernregulars is Tavern Regulars: a daily check-in realm for
// Gno.land. Regulars check in once per UTC day, build streaks, earn
// tavern titles, and sign the guestbook with a short note. Everything
// lives on-chain in this realm — no server, no database, no funds.
//
// Built for the Gnome Tavern Hackathon (DoraHacks / Gno.land).
package tavernregulars

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// MaxMsgLen is the maximum guestbook note length, in bytes.
const MaxMsgLen = 140

// MaxFeed is how many recent check-ins the guestbook feed keeps.
const MaxFeed = 50

// Event types emitted by this realm.
const (
	EventCheckIn    = "CheckIn"
	EventNewRegular = "NewRegular"
	EventBadge      = "BadgeEarned"
)

// Regular is one tavern regular's on-chain record.
type Regular struct {
	Addr        address
	Streak      int64 // streak as of the last check-in
	Best        int64 // best streak ever reached
	Total       int64 // lifetime check-ins
	LastDay     int64 // day number of the last check-in
	JoinedDay   int64 // day number of the first check-in
	SeasonID    int64 // season of the last check-in
	SeasonCount int64 // check-ins inside SeasonID
	LastMsg     string
}

// FeedEntry is one guestbook line: who checked in, when, and their note.
type FeedEntry struct {
	Addr   address
	Day    int64
	Streak int64
	Msg    string
}

var (
	regulars      = avl.NewTree() // address string -> *Regular
	feed          []FeedEntry     // newest first, capped at MaxFeed
	totalRegulars int64
	totalCheckIns int64
)

// CheckIn records today's visit for the caller. One check-in per UTC
// day: checking in on consecutive days grows the streak, missing a day
// resets it to 1. msg is an optional guestbook note (max 140 bytes).
// Returns the caller's new streak.
func CheckIn(cur realm, msg string) int64 {
	caller := cur.Previous().Address()
	today := DayNumber(time.Now().Unix())
	return checkInAt(caller, today, msg)
}

// checkInAt is the day-parameterised core of CheckIn, split out so the
// multi-day rules can be tested without a chain clock.
func checkInAt(caller address, today int64, msg string) int64 {
	msg = sanitizeMsg(msg)
	key := caller.String()

	var reg *Regular
	isNew := false
	if v := regulars.Get(key); v != nil {
		reg = v.(*Regular)
	} else {
		reg = &Regular{Addr: caller, LastDay: -1, JoinedDay: today, SeasonID: SeasonOf(today)}
		isNew = true
	}

	next, ok := NextStreak(reg.LastDay, reg.Streak, today)
	if !ok {
		panic("tavernregulars: already checked in today — come back tomorrow")
	}

	oldBadge := BadgeFor(LiveStreak(reg.LastDay, reg.Streak, today))
	reg.Streak = next
	if next > reg.Best {
		reg.Best = next
	}
	reg.Total++
	reg.LastDay = today
	reg.LastMsg = msg
	if season := SeasonOf(today); season != reg.SeasonID {
		reg.SeasonID = season
		reg.SeasonCount = 1
	} else {
		reg.SeasonCount++
	}

	regulars.Set(key, reg)
	totalCheckIns++
	if isNew {
		totalRegulars++
		chain.Emit(EventNewRegular, "addr", key, "day", strconv.FormatInt(today, 10))
	}

	feed = append([]FeedEntry{{Addr: caller, Day: today, Streak: next, Msg: msg}}, feed...)
	if len(feed) > MaxFeed {
		feed = feed[:MaxFeed]
	}

	chain.Emit(EventCheckIn,
		"addr", key,
		"streak", strconv.FormatInt(next, 10),
		"total", strconv.FormatInt(reg.Total, 10),
		"day", strconv.FormatInt(today, 10),
	)
	if badge := BadgeFor(next); badge != oldBadge && !isNew {
		chain.Emit(EventBadge, "addr", key, "badge", badge, "streak", strconv.FormatInt(next, 10))
	}
	return next
}

// GetStreak returns addr's live streak (0 if they missed a day).
func GetStreak(addr address) int64 {
	reg := getRegular(addr)
	if reg == nil {
		return 0
	}
	return LiveStreak(reg.LastDay, reg.Streak, DayNumber(time.Now().Unix()))
}

// GetBestStreak returns addr's best streak ever.
func GetBestStreak(addr address) int64 {
	reg := getRegular(addr)
	if reg == nil {
		return 0
	}
	return reg.Best
}

// GetTotal returns addr's lifetime check-in count.
func GetTotal(addr address) int64 {
	reg := getRegular(addr)
	if reg == nil {
		return 0
	}
	return reg.Total
}

// HasCheckedInToday reports whether addr already checked in today (UTC).
func HasCheckedInToday(addr address) bool {
	reg := getRegular(addr)
	if reg == nil {
		return false
	}
	return reg.LastDay == DayNumber(time.Now().Unix())
}

// GetBadge returns addr's current tavern title.
func GetBadge(addr address) string {
	return BadgeFor(GetStreak(addr))
}

// GetStats returns (total regulars, total check-ins).
func GetStats() (int64, int64) {
	return totalRegulars, totalCheckIns
}

func getRegular(addr address) *Regular {
	if v := regulars.Get(addr.String()); v != nil {
		return v.(*Regular)
	}
	return nil
}

// sanitizeMsg trims a guestbook note and strips characters that would
// break the markdown guestbook (|, <, >, newlines).
func sanitizeMsg(msg string) string {
	msg = strings.TrimSpace(msg)
	var b strings.Builder
	for _, r := range msg {
		switch r {
		case '|', '<', '>', '\n', '\r', '`':
			b.WriteRune(' ')
		default:
			b.WriteRune(r)
		}
		if b.Len() >= MaxMsgLen {
			break
		}
	}
	return strings.TrimSpace(b.String())
}
