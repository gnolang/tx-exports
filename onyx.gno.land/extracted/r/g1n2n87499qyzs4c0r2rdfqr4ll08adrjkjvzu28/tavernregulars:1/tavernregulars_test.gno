package tavernregulars

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

// --- pure streak math -------------------------------------------------

func TestDayNumberAndSeason(t *testing.T) {
	uassert.Equal(t, int64(0), DayNumber(0))
	uassert.Equal(t, int64(0), DayNumber(86399))
	uassert.Equal(t, int64(1), DayNumber(86400))
	uassert.Equal(t, int64(20000), DayNumber(20000*86400+3600))
	uassert.Equal(t, int64(0), SeasonOf(0))
	uassert.Equal(t, int64(0), SeasonOf(6))
	uassert.Equal(t, int64(1), SeasonOf(7))
	uassert.Equal(t, int64(2857), SeasonOf(20000))
}

func TestNextStreak(t *testing.T) {
	// First ever check-in.
	next, ok := NextStreak(-1, 0, 100)
	uassert.Equal(t, true, ok)
	uassert.Equal(t, int64(1), next)
	// Consecutive day extends.
	next, ok = NextStreak(100, 5, 101)
	uassert.Equal(t, true, ok)
	uassert.Equal(t, int64(6), next)
	// Same day is rejected.
	_, ok = NextStreak(100, 5, 100)
	uassert.Equal(t, false, ok)
	// A gap resets to 1.
	next, ok = NextStreak(100, 5, 103)
	uassert.Equal(t, true, ok)
	uassert.Equal(t, int64(1), next)
}

func TestLiveStreak(t *testing.T) {
	uassert.Equal(t, int64(5), LiveStreak(100, 5, 100)) // today
	uassert.Equal(t, int64(5), LiveStreak(100, 5, 101)) // yesterday: still alive
	uassert.Equal(t, int64(0), LiveStreak(100, 5, 102)) // missed a day
}

func TestBadges(t *testing.T) {
	uassert.Equal(t, "First Pint", BadgeFor(1))
	uassert.Equal(t, "New Face", BadgeFor(3))
	uassert.Equal(t, "Familiar Face", BadgeFor(7))
	uassert.Equal(t, "Regular", BadgeFor(14))
	uassert.Equal(t, "Tavern Legend", BadgeFor(30))
	uassert.Equal(t, "Tavern Legend", BadgeFor(365))
}

func TestRankLess(t *testing.T) {
	// Higher live streak wins.
	uassert.Equal(t, true, rankLess(rankKey{live: 5, total: 5, joined: 10}, rankKey{live: 3, total: 99, joined: 1}))
	// Equal streak: more lifetime check-ins wins.
	uassert.Equal(t, true, rankLess(rankKey{live: 5, total: 9, joined: 10}, rankKey{live: 5, total: 5, joined: 1}))
	// Full tie: earlier joiner wins.
	uassert.Equal(t, true, rankLess(rankKey{live: 5, total: 9, joined: 1}, rankKey{live: 5, total: 9, joined: 10}))
	uassert.Equal(t, false, rankLess(rankKey{live: 5, total: 9, joined: 10}, rankKey{live: 5, total: 9, joined: 1}))
}

// --- realm behaviour ----------------------------------------------------

func TestCheckInStreakLifecycle(t *testing.T) {
	// Day 1000: first check-in.
	uassert.Equal(t, int64(1), checkInAt(alice, 1000, "first pint!"))
	// Day 1001 + 1002: streak grows.
	uassert.Equal(t, int64(2), checkInAt(alice, 1001, ""))
	uassert.Equal(t, int64(3), checkInAt(alice, 1002, "third day"))
	reg := getRegular(alice)
	uassert.Equal(t, int64(3), reg.Streak)
	uassert.Equal(t, int64(3), reg.Best)
	uassert.Equal(t, int64(3), reg.Total)
	// Gap: day 1005 resets the streak but keeps the best.
	uassert.Equal(t, int64(1), checkInAt(alice, 1005, "back again"))
	reg = getRegular(alice)
	uassert.Equal(t, int64(1), reg.Streak)
	uassert.Equal(t, int64(3), reg.Best)
	uassert.Equal(t, int64(4), reg.Total)
	uassert.Equal(t, "back again", reg.LastMsg)
}

func TestDoubleCheckInPanics(t *testing.T) {
	checkInAt(bob, 2000, "hi")
	defer func() {
		if r := recover(); r == nil {
			t.Fatalf("expected panic on double check-in")
		}
	}()
	checkInAt(bob, 2000, "again")
}

func TestSeasonCounting(t *testing.T) {
	// Day 700 is season 100; day 706 still season 100; day 707 is 101.
	checkInAt(carol, 700, "")
	checkInAt(carol, 706, "")
	reg := getRegular(carol)
	uassert.Equal(t, int64(100), reg.SeasonID)
	uassert.Equal(t, int64(2), reg.SeasonCount)
	checkInAt(carol, 707, "")
	reg = getRegular(carol)
	uassert.Equal(t, int64(101), reg.SeasonID)
	uassert.Equal(t, int64(1), reg.SeasonCount)
}

func TestMsgSanitize(t *testing.T) {
	uassert.Equal(t, "a b c", sanitizeMsg("  a|b<c  "))
	uassert.Equal(t, "", sanitizeMsg("   "))
	long := strings.Repeat("x", 300)
	uassert.Equal(t, true, len(sanitizeMsg(long)) <= MaxMsgLen)
}

func TestFeedAndStats(t *testing.T) {
	dave := testutils.TestAddress("dave")
	before := totalCheckIns
	checkInAt(dave, 3000, "cheers")
	uassert.Equal(t, before+1, totalCheckIns)
	uassert.Equal(t, true, len(feed) > 0)
	uassert.Equal(t, dave, feed[0].Addr)
	uassert.Equal(t, "cheers", feed[0].Msg)
}

func TestRenderHomeAndBoard(t *testing.T) {
	erin := testutils.TestAddress("erin")
	checkInAt(erin, 4000, "hello tavern")
	checkInAt(erin, 4001, "day two")

	home := Render("")
	uassert.Equal(t, true, strings.Contains(home, "Tavern Regulars"))
	uassert.Equal(t, true, strings.Contains(home, "Top regulars"))
	uassert.Equal(t, true, strings.Contains(home, "Guestbook"))

	board := Render("board")
	uassert.Equal(t, true, strings.Contains(board, "full leaderboard"))

	profile := Render("u/" + erin.String())
	uassert.Equal(t, true, strings.Contains(profile, "Total check-ins:** 2"))
	uassert.Equal(t, true, strings.Contains(profile, "Best streak:** 2"))

	ghost := Render("u/" + testutils.TestAddress("ghost").String())
	uassert.Equal(t, true, strings.Contains(ghost, "never checked in"))
}
