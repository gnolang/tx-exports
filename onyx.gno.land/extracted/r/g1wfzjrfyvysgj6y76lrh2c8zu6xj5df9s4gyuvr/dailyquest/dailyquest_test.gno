// Tests for the Daily Quest Streak realm.
// Realm state is shared across test functions in one `gno test` run
// (same as the atomicswap demo), so every test starts with
// resetTestState(cross(cur)). Caller identity is set with
// testing.SetRealm(testing.NewUserRealm(...)) so crossing calls are
// real cross-realm calls and their panics are aborts caught by
// uassert.AbortsWithMessage.
package dailyquest

import (
	"strings"
	"testing"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// resetTestState restores fresh realm state: a brand-new token ledger,
// empty streak/hodler maps, zero counters and the original quest list.
func resetTestState(cur realm) {
	Token, privateLedger = grc20.NewToken("Quest Ale", "QALE", 0, 0, cur)
	admin = address(adminAddress)
	quests = append([]string{}, defaultQuests...)
	streaks = make(map[address]streak)
	hodlerClaimed = make(map[address]int64)
	totalCheckIns = 0
	totalMinted = 0
}

func TestCheckInFirstTime(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	count := CheckIn(cross(cur))

	uassert.Equal(t, 1, count)
	uassert.Equal(t, 1, StreakOf(alice))
	uassert.Equal(t, 1, totalCheckIns)
	uassert.Equal(t, checkInReward, Token.BalanceOf(alice))
	uassert.Equal(t, checkInReward, Token.TotalSupply())
}

func TestCheckInTwiceSameDayAborts(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	CheckIn(cross(cur))

	uassert.AbortsWithMessage(t, cur, "already checked in today", func() {
		CheckIn(cross(cur))
	})
	uassert.Equal(t, 1, StreakOf(alice))
}

func TestStreakContinuesAndSevenDayBonus(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	// Simulate 6 previous consecutive days ending yesterday.
	day := today()
	streaks[alice] = streak{count: 6, lastDay: day - 1}

	count := CheckIn(cross(cur))

	uassert.Equal(t, 7, count)
	uassert.Equal(t, 7, StreakOf(alice))
	uassert.Equal(t, checkInReward+streak7Bonus, Token.BalanceOf(alice))
}

func TestStreakResetsAfterGap(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	// Last check-in was 3 days ago: streak must restart at 1.
	day := today()
	streaks[alice] = streak{count: 12, lastDay: day - 3}

	CheckIn(cross(cur))

	uassert.Equal(t, 1, StreakOf(alice))
	uassert.Equal(t, 1, totalCheckIns)
}

func TestThirtyDayBonus(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	day := today()
	streaks[alice] = streak{count: 29, lastDay: day - 1}

	count := CheckIn(cross(cur))

	// Day 30 pays check-in + 30-day bonus only (no 7-day bonus at 30).
	uassert.Equal(t, 30, count)
	uassert.Equal(t, 30, StreakOf(alice))
	uassert.Equal(t, checkInReward+streak30Bonus, Token.BalanceOf(alice))
	uassert.True(t, streaks[alice].claimed30)
}

func TestMilestoneBonusesOnceOnly(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	day := today()
	streaks[alice] = streak{count: 13, lastDay: day - 1, claimed7: true}

	count := CheckIn(cross(cur))

	// Day 14: no 7-day bonus again (already claimed), no 30-day yet.
	uassert.Equal(t, 14, count)
	uassert.Equal(t, checkInReward, Token.BalanceOf(alice))
	uassert.Equal(t, 14, StreakOf(alice))
}

func TestHodlerQuestNeedsBalance(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsWithMessage(t, cur, "need at least 100 QALE to claim the Hodler quest", func() {
		HodlerQuest(cross(cur))
	})
}

func TestHodlerQuestSuccessAndOncePerDay(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	mustMint(alice, 100)

	reward := HodlerQuest(cross(cur))

	uassert.Equal(t, hodlerReward, reward)
	uassert.Equal(t, int64(125), Token.BalanceOf(alice))

	uassert.AbortsWithMessage(t, cur, "Hodler quest already claimed today", func() {
		HodlerQuest(cross(cur))
	})
}

func TestSetQuestAdminOnly(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsWithMessage(t, cur, "only admin can set quests", func() {
		SetQuest(cross(cur), 0, "hacked")
	})

	// The realm admin is the hardcoded deployer (questdev) address.
	testing.SetRealm(testing.NewUserRealm(address(adminAddress)))

	SetQuest(cross(cur), 0, "New quest text")
	uassert.Equal(t, "New quest text", quests[0])
}

func TestSetQuestValidation(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	testing.SetRealm(testing.NewUserRealm(address(adminAddress)))

	uassert.AbortsWithMessage(t, cur, "quest index out of range", func() {
		SetQuest(cross(cur), len(quests), "x")
	})
	uassert.AbortsWithMessage(t, cur, "quest index out of range", func() {
		SetQuest(cross(cur), -1, "x")
	})
	uassert.AbortsWithMessage(t, cur, "quest text must not be empty", func() {
		SetQuest(cross(cur), 0, "")
	})
}

func TestRenderHomeAndPaths(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	CheckIn(cross(cur))

	home := Render("")
	uassert.True(t, len(home) > 0)
	uassert.True(t, strings.Contains(home, "Daily Quest Streak"))

	// foo20 pattern: Render paths have no leading slash.
	bal := Render("balance/" + alice.String())
	uassert.True(t, strings.Contains(bal, "10"))

	st := Render("streak/" + alice.String())
	uassert.True(t, strings.Contains(st, "1"))
}

func TestTopStreaksOrdering(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	streaks[alice] = streak{count: 3, lastDay: today()}
	streaks[bob] = streak{count: 9, lastDay: today()}
	streaks[carol] = streak{count: 5, lastDay: today()}

	top := topStreaks(2)

	uassert.Equal(t, 2, len(top))
	uassert.Equal(t, bob, top[0].addr)
	uassert.Equal(t, carol, top[1].addr)
}

func TestQuestOfDay(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	text := QuestOfDay()
	uassert.True(t, len(text) > 0)
	uassert.Equal(t, quests[today()%int64(len(quests))], text)
	// The quest text must be one of the rotating list.
	found := false
	for _, q := range quests {
		if q == text {
			found = true
		}
	}
	uassert.True(t, found)
}

func TestStreakResetClearsMilestoneFlags(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	day := today()

	// Previous run: 12-day streak, 7-day bonus already claimed, then a gap.
	streaks[alice] = streak{count: 12, lastDay: day - 3, claimed7: true}

	CheckIn(cross(cur))
	uassert.Equal(t, 1, StreakOf(alice))
	uassert.False(t, streaks[alice].claimed7)

	// New run reaches day 7 again: the bonus must be paid a second time.
	streaks[alice] = streak{count: 6, lastDay: day - 1, claimed7: false}
	before := Token.BalanceOf(alice)
	CheckIn(cross(cur))
	uassert.Equal(t, 7, StreakOf(alice))
	uassert.Equal(t, checkInReward+streak7Bonus, Token.BalanceOf(alice)-before)
}

func TestStreakBeyondThirty(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	day := today()

	// Day 31 of a run: no milestone bonus, streak keeps counting.
	streaks[alice] = streak{count: 30, lastDay: day - 1, claimed7: true, claimed30: true}
	before := Token.BalanceOf(alice)

	count := CheckIn(cross(cur))

	uassert.Equal(t, 31, count)
	uassert.Equal(t, checkInReward, Token.BalanceOf(alice)-before)
	uassert.Equal(t, 31, StreakOf(alice))
}

func TestRenderMalformedPaths(cur realm, t *testing.T) {
	resetTestState(cross(cur))

	// Malformed addresses do NOT panic: address() conversion of an
	// arbitrary string yields a (zero-balance) address. Verified live.
	uassert.Equal(t, "0\n", Render("balance/!!!"))
	uassert.Equal(t, "0\n", Render("balance/"))
	uassert.Equal(t, "404\n", Render("bogus/path"))
	uassert.Equal(t, "404\n", Render("balance/a/b"))
}

func TestHodlerQuestTotalMinted(cur realm, t *testing.T) {
	resetTestState(cross(cur))
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	mustMint(alice, 100)

	HodlerQuest(cross(cur))

	// totalMinted counts every mint: 100 setup + 25 Hodler reward.
	uassert.Equal(t, int64(125), TotalMinted())
	uassert.Equal(t, int64(125), Token.TotalSupply())
}
