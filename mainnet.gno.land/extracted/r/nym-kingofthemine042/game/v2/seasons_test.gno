package game

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-kingofthemine042/players"
)

func TestScheduleSeason(cur realm, t *testing.T) {
	setup()
	uassert.Equal(t, `{"season":0,"start":0,"end":0,"lengthDays":0}`, SeasonJSON())
	has(t, Render("ranking"), "**Preseason**: ranked matches count here until the first season starts. It is not scheduled yet.")

	testing.SetRealm(testing.NewUserRealm(serverAddr))
	uassert.AbortsWithMessage(t, cur, "game: only the admin schedules the seasons", func() {
		ScheduleSeason(cross(cur), testStart+100, 30)
	})
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	uassert.AbortsWithMessage(t, cur, "game: a season starts in the future, within 366 days", func() {
		ScheduleSeason(cross(cur), testStart, 30)
	})
	uassert.AbortsWithMessage(t, cur, "game: a season starts in the future, within 366 days", func() {
		ScheduleSeason(cross(cur), testStart*1000, 30) // milliseconds
	})
	uassert.AbortsWithMessage(t, cur, "game: a season length is from 0 to 366 days", func() {
		ScheduleSeason(cross(cur), testStart+100, 367)
	})
	uassert.AbortsWithMessage(t, cur, "game: a season length is from 0 to 366 days", func() {
		ScheduleSeason(cross(cur), testStart+100, -1)
	})
	uassert.AbortsWithMessage(t, cur, "game: a length needs a start", func() {
		ScheduleSeason(cross(cur), 0, 30)
	})

	// Season 1 in 100 seconds, then a season every 30 days.
	ScheduleSeason(cross(cur), testStart+100, 30)
	uassert.Equal(t, `{"season":0,"start":0,"end":1800000100,"lengthDays":30}`, SeasonJSON())
	has(t, Render("ranking"), "**Preseason** until 15 Jan 2027 08:01 UTC, when Season 1 starts.")
	testNow = testStart + 100
	uassert.Equal(t, `{"season":1,"start":1800000100,"end":1802592100,"lengthDays":30}`, SeasonJSON())

	// The seasons follow by themselves, with no transaction.
	testNow = testStart + 100 + 65*secondsPerDay
	uassert.Equal(t, `{"season":3,"start":1805184100,"end":1807776100,"lengthDays":30}`, SeasonJSON())

	// The admin moves the next start: the season running ends then, and none follows by itself.
	ScheduleSeason(cross(cur), testNow+50, 0)
	uassert.Equal(t, `{"season":3,"start":1805184100,"end":1805616150,"lengthDays":0}`, SeasonJSON())
	testNow += 50
	uassert.Equal(t, `{"season":4,"start":1805616150,"end":0,"lengthDays":0}`, SeasonJSON())
	testNow += 400 * secondsPerDay
	uassert.Equal(t, `{"season":4,"start":1805616150,"end":0,"lengthDays":0}`, SeasonJSON())
	has(t, Render("ranking"), "**Season 4** since 21 Mar 2027 08:02 UTC. Its end is not scheduled yet.")

	// A season scheduled, then cancelled: the season running goes on.
	ScheduleSeason(cross(cur), testNow+10, 7)
	ScheduleSeason(cross(cur), 0, 0)
	testNow += 20
	uassert.Equal(t, `{"season":4,"start":1805616150,"end":0,"lengthDays":0}`, SeasonJSON())
}

func TestSeasonRatings(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	alice, bob := testutils.TestAddress("season_alice"), testutils.TestAddress("season_bob")
	RecordMatch(cross(cur), 1, 0, 0, -1, -1, testStart-400, testStart-220, seat(alice, 0, 0, 1, 1)+seat(bob, 1, 1, 1, 1), "")
	reach(alice, 500) // level 5: ranked matches open
	reach(bob, 500)
	aliceID, _ := players.PlayerIDOf(alice)
	bobID, _ := players.PlayerIDOf(bob)
	aliceText, bobText := strconv.FormatUint(aliceID, 10), strconv.FormatUint(bobID, 10)

	// The preseason: alice beats bob.
	RecordMatch(cross(cur), 2, 0, 0, 0, -1, testStart-200, testStart-20, seat(alice, 0, 0, 2, 2)+seat(bob, 1, 1, 1, 1), "")
	has(t, RankingJSON(0, 0, 10), `{"board":0,"season":0,"total":2,"players":[{"rank":1,"value":1016,"playerId":`+aliceText+`,`)

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	ScheduleSeason(cross(cur), testStart+100, 30)
	testNow = testStart + 200

	// Season 1: the season ratings start again at 1000; the all-time ratings go on.
	has(t, CardJSON(aliceID), `{"season":1,"ranks":[0,0,`)
	has(t, CardJSON(aliceID), `"ratings":[1000,1000],"allTimeRatings":[1016,1000],`)
	uassert.Equal(t, `{"board":0,"season":1,"total":0,"players":[]}`, RankingJSON(0, 0, 10))
	has(t, Render("player/"+aliceText), "Season 1 rating: 1000 in 1v1, 1000 in 2v2\n\nAll-time rating: 1016 in 1v1, 1000 in 2v2")

	// Bob beats alice: 16 in the season, where both start at 1000; 17 all-time, where alice was ahead.
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	RecordMatch(cross(cur), 3, 0, 0, 0, -1, testStart+10, testStart+190, seat(bob, 0, 1, 2, 2)+seat(alice, 1, 0, 1, 1), "")
	has(t, ResultJSON(3), `"eloDelta":16,`)
	has(t, ResultJSON(3), `"eloDelta":-16,`)
	uassert.Equal(t, int64(1001), players.Elo(bobID, 0))
	uassert.Equal(t, int64(999), players.Elo(aliceID, 0))
	has(t, RankingJSON(0, 0, 10), `{"board":0,"season":1,"total":2,"players":[{"rank":1,"value":1016,"playerId":`+bobText+`,`)
	has(t, CardJSON(aliceID), `{"season":1,"ranks":[2,0,`)
	has(t, CardJSON(aliceID), `"ratings":[984,1000],"allTimeRatings":[999,1000],`)

	// Each player's seasons stay, with the rating and the rank each ended with.
	uassert.Equal(t, `[{"season":1,"ratings":[984,1000],"ranks":[2,0]},{"season":0,"ratings":[1016,1000],"ranks":[1,0]}]`, SeasonsJSON(aliceID))
	has(t, Render("player/"+aliceText), "## Seasons\n\n| Season | 1v1 | 2v2 |\n|---|---|---|\n"+
		"| [Season 1](:ranking?season=1) | 984 (#2) | — |\n| [Preseason](:ranking?season=0) | 1016 (#1) | — |\n")
	uassert.Equal(t, "[]", SeasonsJSON(999_999))

	// The preseason stays as it ended.
	has(t, SeasonRankingJSON(0, 0, 0, 10), `{"board":0,"season":0,"total":2,"players":[{"rank":1,"value":1016,"playerId":`+aliceText+`,`)
	has(t, SeasonRankingJSON(0, 0, 1, 10), `"players":[{"rank":2,"value":984,"playerId":`+bobText+`,`)
	uassert.Equal(t, `{"board":0,"season":0,"total":2,"players":[]}`, SeasonRankingJSON(0, 0, 2, 10))
	has(t, SeasonRankingJSON(1, 0, 0, 1), `"total":2,"players":[{"rank":1,"value":1016,"playerId":`+bobText+`,`)
	uassert.PanicsWithMessage(t, cur, "game: unknown season", func() { SeasonRankingJSON(2, 0, 0, 10) })
	uassert.PanicsWithMessage(t, cur, "game: unknown format", func() { SeasonRankingJSON(0, 2, 0, 10) })

	page := Render("ranking")
	has(t, page, "**Season 1**: 15 Jan 2027 08:01 UTC to 14 Feb 2027 08:01 UTC. Every player starts a season at 1000.")
	has(t, page, "| 1 | [Player #"+bobText+"](:player/"+bobText+") | 1016 | 5 |")
	has(t, page, "## Seasons gone\n\n[Preseason](:ranking?season=0)\n")
	past := Render("ranking?season=0")
	has(t, past, "# Preseason ranking\n\nHow Preseason ended. [See the current ranking](:ranking)")
	has(t, past, "| 1 | [Player #"+aliceText+"](:player/"+aliceText+") | 1016 | 5 |")
	uassert.False(t, strings.Contains(past, "## Level"), "no level ranking for a season gone")
	uassert.Equal(t, "# Season not found\n", Render("ranking?season=2"))
	uassert.Equal(t, "# Season not found\n", Render("ranking?season=-1"))
	uassert.Equal(t, "# Season not found\n", Render("ranking?season=[x](y)"))
	has(t, Render(""), "## Best duellists · Season 1\n\n")
}

// A player who can no longer stand in the rankings leaves those of the
// season running; the seasons gone stay as they ended.
func TestLeavingKeepsTheSeasonsGone(t *testing.T) {
	setup()
	var playerProfile profile
	playerProfile.joinSeason(7, 0)
	moveRating(&playerProfile, 7, 0, 1016)
	playerProfile.joinSeason(7, 1)
	uassert.False(t, playerProfile.in[0], "a new season starts out of the ranking")
	moveRating(&playerProfile, 7, 0, 990)
	moveRating(&playerProfile, 7, 0, 990)
	moveLevel(&playerProfile, 7, 0, 600)
	uassert.Equal(t, 1, seasonSize(0, 0))
	uassert.Equal(t, 1, seasonSize(0, 1))
	uassert.Equal(t, 1, rankOf(playerProfile, 7, 0, 1))
	uassert.Equal(t, 0, rankOf(playerProfile, 7, 0, 0), "a rank is read in the player's season only")

	leaveRankings(&playerProfile, 7, 600, 1)
	uassert.Equal(t, 0, seasonSize(0, 1))
	uassert.Equal(t, 1, seasonSize(0, 0), "the preseason stays as it ended")
	uassert.Equal(t, 0, boards[levelBoard].Size())
	uassert.Equal(t, 0, rankOf(playerProfile, 7, 0, 1))
	has(t, SeasonRankingJSON(0, 0, 0, 10), `"total":1,"players":[{"rank":1,"value":1016,"playerId":7,`)

	saveProfile(7, playerProfile)
	uassert.Equal(t, `[{"season":1,"ratings":[990,1000],"ranks":[0,0]},{"season":0,"ratings":[1016,1000],"ranks":[1,0]}]`, SeasonsJSON(7))

	// In a later season, nothing of theirs is left to remove.
	moveRating(&playerProfile, 7, 1, 1020)
	leaveRankings(&playerProfile, 7, 600, 2)
	uassert.Equal(t, 1, seasonSize(1, 1))
}
