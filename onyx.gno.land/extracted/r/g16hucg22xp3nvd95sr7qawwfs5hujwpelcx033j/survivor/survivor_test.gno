package survivor

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Unit tests cover the pure logic and the state flow: points math, day
// math, create, stake and unstake, check-in, streak reset, tickets,
// leaderboards, draw, end season. The live send and banker moves are
// not covered here. A unit test cannot be a tx origin, so those run
// in filetests/z0_survivor_filetest.gno instead.
//
// Note: tests in one package share realm state, so every test creates
// its own season and uses the returned id, never a hardcoded 0.

func TestCalcPoints(cur realm, t *testing.T) {
	uassert.Equal(t, int64(110), calcPoints(1), "streak 1 pays 110")
	uassert.Equal(t, int64(150), calcPoints(5), "streak 5 pays 150")
	uassert.Equal(t, int64(190), calcPoints(9), "streak 9 pays 190")
	uassert.Equal(t, int64(200), calcPoints(10), "streak 10 caps at 200")
	uassert.Equal(t, int64(200), calcPoints(50), "streak 50 stays capped at 200")
}

func TestDayIndex(cur realm, t *testing.T) {
	uassert.Equal(t, int64(-1), dayIndex(999, 1000), "before start is -1")
	uassert.Equal(t, int64(0), dayIndex(1000, 1000), "start height is day 0")
	uassert.Equal(t, int64(0), dayIndex(1099, 1000), "last block of day 0")
	uassert.Equal(t, int64(1), dayIndex(1100, 1000), "day 1 starts at +100")
	uassert.Equal(t, int64(2), dayIndex(1250, 1000), "day 2")
}

func TestCreateSeason(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	id := createSeason("Alpha", 2, 5_000_000, creator, 1000)
	info := GetSeason(id)
	uassert.Equal(t, "Alpha", info.Name, "name")
	uassert.Equal(t, creator, info.Creator, "creator")
	uassert.Equal(t, int64(1000), info.StartHeight, "start height")
	uassert.Equal(t, int64(1200), info.EndHeight, "end height is start plus days")
	uassert.Equal(t, int64(5_000_000), info.Pot, "pot")
	uassert.Equal(t, false, info.Ended, "not ended")
	uassert.Equal(t, int64(0), info.Tickets, "no tickets yet")
	uassert.Equal(t, id, LatestSeasonID(), "latest is this season")

	id2 := createSeason("Beta", 7, 1_000_000, creator, 2000)
	uassert.Equal(t, id+1, id2, "ids grow by one")
	uassert.Equal(t, id2, LatestSeasonID(), "latest is the new season")

	uassert.PanicsWithMessage(t, cur, "name required", func() {
		createSeason("", 2, 1000, creator, 1000)
	})
	uassert.PanicsWithMessage(t, cur, "days must be at least 1", func() {
		createSeason("Nope", 0, 1000, creator, 1000)
	})
	uassert.PanicsWithMessage(t, cur, "pot must be positive", func() {
		createSeason("Nope", 2, 0, creator, 1000)
	})
	uassert.PanicsWithMessage(t, cur, "unknown season", func() {
		GetSeason(9999)
	})
}

func TestStakeUnstake(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	stake(id, alice)
	uassert.Equal(t, true, GetPlayer(id, alice).Staked, "staked")

	uassert.PanicsWithMessage(t, cur, "already staked", func() {
		stake(id, alice)
	})

	unstake(id, alice)
	uassert.Equal(t, false, GetPlayer(id, alice).Staked, "unstaked")

	uassert.PanicsWithMessage(t, cur, "not staked", func() {
		unstake(id, alice)
	})

	uassert.PanicsWithMessage(t, cur, "unknown season", func() {
		stake(9999, alice)
	})
}

func TestStakeAfterEnd(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 1, 5_000_000, creator, 1000)
	endSeason(id, 1100)

	uassert.PanicsWithMessage(t, cur, "season ended", func() {
		stake(id, alice)
	})
}

func TestCheckInFlow(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	checkIn(id, alice, 1000)
	p := GetPlayer(id, alice)
	uassert.Equal(t, int64(1), p.Streak, "streak 1 on first check-in")
	uassert.Equal(t, int64(1), p.Longest, "longest 1")
	uassert.Equal(t, int64(110), p.Points, "110 points on day 0")
	uassert.Equal(t, int64(1), p.Tickets, "1 ticket, unstaked")

	uassert.PanicsWithMessage(t, cur, "already checked in today", func() {
		checkIn(id, alice, 1050)
	})

	checkIn(id, alice, 1100)
	p = GetPlayer(id, alice)
	uassert.Equal(t, int64(2), p.Streak, "streak 2 on day 1")
	uassert.Equal(t, int64(230), p.Points, "110 plus 120")
	uassert.Equal(t, int64(2), p.Tickets, "2 tickets")

	checkIn(id, alice, 1400)
	p = GetPlayer(id, alice)
	uassert.Equal(t, int64(1), p.Streak, "missed days reset the streak")
	uassert.Equal(t, int64(2), p.Longest, "longest stays 2 after reset")
	uassert.Equal(t, int64(340), p.Points, "230 plus 110 after reset")
}

func TestCheckInStakedBonus(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)
	stake(id, alice)

	checkIn(id, alice, 1000)
	p := GetPlayer(id, alice)
	uassert.Equal(t, int64(2), p.Tickets, "staked check-in gives 2 tickets")

	st := mustSeason(id)
	uassert.Equal(t, 2, len(st.tickets), "season holds 2 ticket entries")
	uassert.Equal(t, int64(2), GetSeason(id).Tickets, "season ticket count is 2")
}

func TestCheckInSeasonOver(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 1, 5_000_000, creator, 1000)

	uassert.PanicsWithMessage(t, cur, "season over", func() {
		checkIn(id, alice, 1100)
	})

	uassert.PanicsWithMessage(t, cur, "unknown season", func() {
		checkIn(9999, alice, 1000)
	})
}

func TestDrawWinners(cur realm, t *testing.T) {
	a := testutils.TestAddress("a")
	b := testutils.TestAddress("b")
	c := testutils.TestAddress("c")
	d := testutils.TestAddress("d")
	tickets := []address{a, a, b, b, c, d}

	first := drawWinners(tickets, 5000, 3)
	second := drawWinners(tickets, 5000, 3)
	uassert.Equal(t, 3, len(first), "draws 3 winners")
	uassert.Equal(t, len(second), len(first), "same seed, same count")
	for i := range first {
		uassert.Equal(t, second[i], first[i], "same seed, same winners")
	}
	seen := map[string]bool{}
	for _, w := range first {
		uassert.Equal(t, false, seen[w.String()], "winners are distinct")
		seen[w.String()] = true
	}

	one := drawWinners([]address{a, a, a}, 5000, 3)
	uassert.Equal(t, 1, len(one), "one holder means one winner")
	uassert.Equal(t, a, one[0], "the only holder wins")

	none := drawWinners([]address{}, 5000, 3)
	uassert.Equal(t, 0, len(none), "no tickets means no winners")
}

func TestEndSeason(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	id := createSeason("Alpha", 2, 9_000_000, creator, 1000)
	checkIn(id, alice, 1000)
	checkIn(id, bob, 1000)
	checkIn(id, alice, 1100)

	uassert.PanicsWithMessage(t, cur, "season not over yet", func() {
		endSeason(id, 1199)
	})

	payments := endSeason(id, 1200)
	total := int64(0)
	for _, p := range payments {
		total += p.amount
	}
	uassert.Equal(t, int64(9_000_000), total, "payouts sum to the pot")
	uassert.True(t, len(payments) >= 1 && len(payments) <= 3, "1 to 3 winners")
	uassert.Equal(t, true, GetSeason(id).Ended, "season ended")
	uassert.Equal(t, len(payments), len(GetSeason(id).Winners), "winners recorded")

	uassert.PanicsWithMessage(t, cur, "season already ended", func() {
		endSeason(id, 1300)
	})
	uassert.PanicsWithMessage(t, cur, "season ended", func() {
		checkIn(id, alice, 1300)
	})
}

func TestEndSeasonNoTickets(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	id := createSeason("Alpha", 1, 4_000_000, creator, 1000)
	payments := endSeason(id, 1100)
	uassert.Equal(t, 1, len(payments), "one payout with no tickets")
	uassert.Equal(t, creator, payments[0].to, "pot goes back to the creator")
	uassert.Equal(t, int64(4_000_000), payments[0].amount, "full pot back")
}

func TestLeaderboards(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)

	checkIn(id, alice, 1000)
	checkIn(id, alice, 1100)
	checkIn(id, alice, 1200)
	checkIn(id, bob, 1000)
	checkIn(id, carol, 1000)
	checkIn(id, carol, 1100)

	byPoints := LeaderboardPoints(id)
	uassert.Equal(t, 3, len(byPoints), "3 players ranked")
	uassert.Equal(t, alice, byPoints[0].User, "alice leads on points")
	uassert.Equal(t, int64(360), byPoints[0].Points, "110 plus 120 plus 130")
	uassert.Equal(t, carol, byPoints[1].User, "carol second on points")
	uassert.Equal(t, bob, byPoints[2].User, "bob last on points")

	byStreak := LeaderboardStreaks(id)
	uassert.Equal(t, alice, byStreak[0].User, "alice leads on streak")
	uassert.Equal(t, int64(3), byStreak[0].Longest, "alice longest is 3")
}

func TestRender(cur realm, t *testing.T) {
	creator := testutils.TestAddress("creator")
	alice := testutils.TestAddress("alice")
	id := createSeason("Alpha", 7, 5_000_000, creator, 1000)
	checkIn(id, alice, 1000)
	out := Render("")
	uassert.True(t, strings.Contains(out, "Streak Survivor"), "render names the game")
	uassert.True(t, strings.Contains(out, "Alpha"), "render names the season")
	uassert.True(t, strings.Contains(out, "5000000"), "render shows the pot")
	uassert.True(t, strings.Contains(out, alice.String()), "render lists the player")

	mine := Render("/" + alice.String())
	uassert.True(t, strings.Contains(mine, "110 points"), "user view shows points")

	none := Render("/" + testutils.TestAddress("nobody").String())
	uassert.True(t, strings.Contains(none, "No activity"), "user view handles strangers")
}
