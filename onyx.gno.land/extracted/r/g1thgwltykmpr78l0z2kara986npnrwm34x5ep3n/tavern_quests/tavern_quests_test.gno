package tavern_quests

import (
	"chain"
	"sort"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1thgwltykmpr78l0z2kara986npnrwm34x5ep3n/tavern_inn"
)

const (
	testWeek   int64 = 2857
	testSecond int64 = testWeek * 7 * 86400
)

// The runner shares realm state across tests. Each test uses fresh Inn callers.
func resetTestState() {
	profiles = avl.NewTree()
	recentClaims = [recentClaimsLimit]claimEntry{}
	claimsHead, claimsCount = 0, 0
	topByPoints = leaderboard{}
	totalProfiles, totalClaims = 0, 0
}

func testAddress(name string) address {
	return chain.PackageAddress("gno.land/r/test/quests_" + name)
}

func userAt(addr address, second int64) testing.Context {
	return testing.Context{
		CurrentRealm: testing.NewUserRealm(addr),
		OriginCaller: addr,
		Time:         time.Unix(second, 0),
	}
}

// SetContext expects a wrapper frame, as used by testing.SetRealm.
func setTestContext(ctx testing.Context) {
	testing.SetContext(ctx)
}

func wantAbort(t *testing.T, message string, call func()) {
	t.Helper()
	if got := revive(call); got != message {
		t.Fatalf("panic = %v, want %q", got, message)
	}
}

func wantStats(t *testing.T, wantProfiles, wantClaims, wantWeek int64) {
	t.Helper()
	profiles, claims, week := Stats()
	if profiles != wantProfiles || claims != wantClaims || week != wantWeek {
		t.Fatalf("Stats = (%d, %d, %d), want (%d, %d, %d)", profiles, claims, week, wantProfiles, wantClaims, wantWeek)
	}
}

func wantProfile(t *testing.T, addr address, want QuestProfile) {
	t.Helper()
	if got, ok := GetQuestProfile(addr); !ok || got != want {
		t.Fatalf("GetQuestProfile(%s) = (%v, %v), want (%v, true)", addr.String(), got, ok, want)
	}
}

func wantText(t *testing.T, text, fragment string) {
	t.Helper()
	if !strings.Contains(text, fragment) {
		t.Fatalf("missing %q in rendered Markdown:\n%s", fragment, text)
	}
}

func TestWeeklyClaimHappyPath(cur realm, t *testing.T) {
	resetTestState()
	addr := testAddress("first")
	setTestContext(userAt(addr, testSecond))
	if profile, ok := GetQuestProfile(addr); ok || profile != (QuestProfile{}) || HasClaimedWeek(addr, testWeek) {
		t.Fatalf("unseen address returned a quest profile or claim")
	}
	wantStats(t, 0, 0, testWeek)
	tavern_inn.CheckIn(cross(cur), "tea", "")
	innBefore, ok := tavern_inn.GetRegular(addr)
	if !ok || tavern_inn.EffectiveStreak(addr) != 1 {
		t.Fatalf("the first Hearth check-in did not seed a streak of 1")
	}

	if got := ClaimWeekly(cross(cur)); got != "Week 2857 claimed. Earned 10 Quest Points (10 total). Weeks completed: 1." {
		t.Fatalf("ClaimWeekly = %q", got)
	}
	want := QuestProfile{QuestPoints: 10, WeeksCompleted: 1, QuestStreak: 1, LastClaimWeek: testWeek}
	wantProfile(t, addr, want)
	snapshot, _ := GetQuestProfile(addr)
	snapshot.QuestPoints = 1000
	wantProfile(t, addr, want)
	if !HasClaimedWeek(addr, testWeek) || HasClaimedWeek(addr, testWeek+1) || CurrentWeek() != testWeek {
		t.Fatalf("weekly claim lookup or current week is incorrect")
	}
	if innAfter, ok := tavern_inn.GetRegular(addr); !ok || innAfter != innBefore {
		t.Fatalf("claim changed the Hearth profile")
	}
	wantStats(t, 1, 1, testWeek)
}

func TestWeeklyClaimStreakTiers(cur realm, t *testing.T) {
	resetTestState()
	for _, tier := range []struct {
		days   int64
		points int64
	}{{days: 3, points: 15}, {days: 7, points: 20}} {
		addr := testAddress(ufmt.Sprintf("tier_%d", tier.days))
		for day := int64(0); day < tier.days; day++ {
			setTestContext(userAt(addr, testSecond+day*86400))
			tavern_inn.CheckIn(cross(cur), "ale", "")
		}
		if got := tavern_inn.EffectiveStreak(addr); got != tier.days {
			t.Fatalf("Hearth streak = %d, want %d", got, tier.days)
		}
		ClaimWeekly(cross(cur))
		wantProfile(t, addr, QuestProfile{QuestPoints: tier.points, WeeksCompleted: 1, QuestStreak: 1, LastClaimWeek: testWeek})
	}
	wantStats(t, 2, 2, testWeek)
}

func TestDuplicateWeeklyClaim(cur realm, t *testing.T) {
	resetTestState()
	addr := testAddress("duplicate")
	setTestContext(userAt(addr, testSecond))
	tavern_inn.CheckIn(cross(cur), "tea", "")
	ClaimWeekly(cross(cur))
	board, claim := topByPoints, recentClaim(0)

	setTestContext(userAt(addr, testSecond+86400))
	tavern_inn.CheckIn(cross(cur), "tea", "")
	wantAbort(t, "already claimed this week or later", func() { ClaimWeekly(cross(cur)) })
	wantProfile(t, addr, QuestProfile{QuestPoints: 10, WeeksCompleted: 1, QuestStreak: 1, LastClaimWeek: testWeek})
	wantStats(t, 1, 1, testWeek)
	if topByPoints != board || claimsCount != 1 || claimsHead != 1 || recentClaim(0) != claim {
		t.Fatalf("duplicate claim changed recent claims or leaderboard")
	}
}

func TestWeeklyClaimRequiresEligibleRegular(cur realm, t *testing.T) {
	resetTestState()
	endOfWeek := testSecond + 7*86400 - 1
	setTestContext(userAt(testAddress("unregistered"), endOfWeek))
	wantAbort(t, "check in at the Hearth first", func() { ClaimWeekly(cross(cur)) })

	addr := testAddress("stale")
	setTestContext(userAt(addr, endOfWeek))
	tavern_inn.CheckIn(cross(cur), "tea", "")
	setTestContext(userAt(addr, endOfWeek+1))
	if tavern_inn.EffectiveStreak(addr) != 1 {
		t.Fatalf("previous week's check-in should still have an active streak at rollover")
	}
	wantAbort(t, "check in at the Hearth this week", func() { ClaimWeekly(cross(cur)) })

	setTestContext(userAt(addr, endOfWeek+1+86400))
	if tavern_inn.EffectiveStreak(addr) != 0 {
		t.Fatalf("Hearth streak should expire after a missed day")
	}
	wantAbort(t, "an active Hearth streak is required", func() { ClaimWeekly(cross(cur)) })
	wantStats(t, 0, 0, testWeek+1)
	if _, ok := GetQuestProfile(addr); ok || claimsCount != 0 || topByPoints.count != 0 {
		t.Fatalf("ineligible claim changed quest state")
	}
}

func TestClaimWeekRolloverAndStreakReset(cur realm, t *testing.T) {
	resetTestState()
	addr := testAddress("rollover")
	endOfWeek := testSecond + 7*86400 - 1
	setTestContext(userAt(addr, endOfWeek))
	tavern_inn.CheckIn(cross(cur), "mead", "")
	ClaimWeekly(cross(cur))
	wantStats(t, 1, 1, testWeek)

	setTestContext(userAt(addr, endOfWeek+1))
	if CurrentWeek() != testWeek+1 || HasClaimedWeek(addr, CurrentWeek()) {
		t.Fatalf("first second of the next week is incorrect")
	}
	tavern_inn.CheckIn(cross(cur), "mead", "")
	ClaimWeekly(cross(cur))
	wantProfile(t, addr, QuestProfile{QuestPoints: 20, WeeksCompleted: 2, QuestStreak: 2, LastClaimWeek: testWeek + 1})
	wantStats(t, 1, 2, testWeek+1)

	setTestContext(userAt(addr, testSecond+3*7*86400))
	tavern_inn.CheckIn(cross(cur), "mead", "")
	ClaimWeekly(cross(cur))
	wantProfile(t, addr, QuestProfile{QuestPoints: 30, WeeksCompleted: 3, QuestStreak: 1, LastClaimWeek: testWeek + 3})
	if !HasClaimedWeek(addr, testWeek+3) || HasClaimedWeek(addr, testWeek+2) ||
		topByPoints.count != 1 || topByPoints.entries[0] != (ranking{addr: addr, score: 30}) {
		t.Fatalf("claim lookup or leaderboard update is incorrect after skipping a week")
	}
	wantStats(t, 1, 3, testWeek+3)
}

func TestWeeklyClaimGuards(cur realm, t *testing.T) {
	resetTestState()
	addr := testAddress("guards")
	setTestContext(userAt(addr, testSecond))
	tavern_inn.CheckIn(cross(cur), "tea", "")

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	wantAbort(t, "attached coins are not accepted", func() { ClaimWeekly(cross(cur)) })

	ctx := userAt(addr, testSecond)
	ctx.CurrentRealm = testing.NewCodeRealm("gno.land/r/test/wrapper")
	setTestContext(ctx)
	wantAbort(t, "direct user call required", func() { ClaimWeekly(cross(cur)) })

	for _, second := range []int64{0, -7 * 86400} {
		setTestContext(userAt(addr, second))
		wantAbort(t, "invalid block week", func() { ClaimWeekly(cross(cur)) })
	}
	setTestContext(userAt(addr, testSecond))
	wantStats(t, 0, 0, testWeek)
	if _, ok := GetQuestProfile(addr); ok || claimsCount != 0 || topByPoints.count != 0 {
		t.Fatalf("rejected call changed quest state")
	}
	ClaimWeekly(cross(cur))
	wantStats(t, 1, 1, testWeek)
}

func TestBoundedStorageAndLeaderboardTies(cur realm, t *testing.T) {
	resetTestState()
	const claimTotal = 60
	keys := make([]string, 0, claimTotal)
	for i := 0; i < claimTotal; i++ {
		addr := testAddress(ufmt.Sprintf("patron_%d", i))
		keys = append(keys, addr.String())
		setTestContext(userAt(addr, testSecond))
		tavern_inn.CheckIn(cross(cur), "coffee", "")
		ClaimWeekly(cross(cur))
	}
	wantStats(t, claimTotal, claimTotal, testWeek)
	if claimsCount != 50 || len(recentClaims) != 50 || topByPoints.count != 20 || len(topByPoints.entries) != 20 {
		t.Fatalf("bounded storage has incorrect sizes")
	}
	for i := 0; i < claimsCount; i++ {
		want := claimEntry{week: testWeek, addr: address(keys[claimTotal-1-i]), points: 10}
		if got := recentClaim(i); got != want {
			t.Fatalf("recent claim %d = %v, want %v", i, got, want)
		}
	}
	home := Render("")
	if strings.Count(home, "| 2857 | g1") != 10 {
		t.Fatalf("home should show exactly 10 recent claims")
	}
	newest := "| 2857 | " + keys[59] + " |"
	tenth := "| 2857 | " + keys[50] + " |"
	wantText(t, home, newest)
	wantText(t, home, tenth)
	if strings.Index(home, newest) >= strings.Index(home, tenth) {
		t.Fatalf("home should show recent claims in newest-first order")
	}

	sort.Strings(keys)
	for i := 0; i < topByPoints.count; i++ {
		want := ranking{addr: address(keys[i]), score: 10}
		if got := topByPoints.entries[i]; got != want {
			t.Fatalf("tied rank %d = %v, want %v", i+1, got, want)
		}
	}
	last := address(keys[claimTotal-1])
	setTestContext(userAt(last, testSecond+7*86400))
	tavern_inn.CheckIn(cross(cur), "coffee", "")
	ClaimWeekly(cross(cur))
	if topByPoints.count != 20 || topByPoints.entries[0] != (ranking{addr: last, score: 20}) ||
		topByPoints.entries[19] != (ranking{addr: address(keys[18]), score: 10}) {
		t.Fatalf("higher score outside the top 20 did not enter and displace the lowest rank")
	}
	wantStats(t, claimTotal, claimTotal+1, testWeek+1)
}

func TestQuestRenderRoutesAndEscaping(cur realm, t *testing.T) {
	resetTestState()
	addr, unnamed := testAddress("named"), testAddress("unnamed")
	setTestContext(userAt(addr, testSecond))
	empty := Render("")
	wantText(t, empty, "No quests claimed yet.")
	wantText(t, empty, "No ranked quest profiles yet.")

	tavern_inn.CheckIn(cross(cur), "tea", "")
	tavern_inn.SetNickname(cross(cur), "*Tea* _Keeper_")
	ClaimWeekly(cross(cur))
	setTestContext(userAt(unnamed, testSecond))
	tavern_inn.CheckIn(cross(cur), "ale", "")
	ClaimWeekly(cross(cur))

	home := Render("")
	if home != Render("/") {
		t.Fatalf("empty and slash home routes differ")
	}
	wantText(t, home, "**Current UTC week:** 2857")
	wantText(t, home, "[Hearth]("+hearthPath+")")
	wantText(t, home, webPath+"$help&func=ClaimWeekly")
	wantText(t, home, "## Recent Claims")
	wantText(t, home, "## Top 20 Quest Leaderboard")
	if strings.Count(home, `| \*Tea\* \_Keeper\_ |`) != 2 || strings.Contains(home, "*Tea* _Keeper_") {
		t.Fatalf("nickname should be escaped in both tables")
	}
	if strings.Count(home, "| "+unnamed.String()+" |") != 2 {
		t.Fatalf("both tables should fall back to the address")
	}
	setTestContext(userAt(addr, testSecond))
	tavern_inn.SetNickname(cross(cur), "\u200b")
	if strings.Count(Render(""), "| "+addr.String()+" |") != 2 {
		t.Fatalf("both tables should fall back to the address when sanitization empties the nickname")
	}
	guide := Render("guide")
	wantText(t, guide, "# How to Claim")
	wantText(t, guide, "gnokey maketx call")
	wantText(t, guide, "-func ClaimWeekly")
	const unknown = "unknown/<script>"
	fallback := Render(unknown)
	wantText(t, fallback, "# Not found")
	wantText(t, fallback, "[Return to Tavern Quests]("+webPath+")")
	if strings.Contains(fallback, unknown) {
		t.Fatalf("fallback echoed the unknown path")
	}
}
