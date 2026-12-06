package tavern_inn

import (
	"chain"
	"chain/runtime"
	"sort"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const testDay int64 = 20000

var (
	alice = chain.PackageAddress("gno.land/r/test/alice")
	bob   = chain.PackageAddress("gno.land/r/test/bob")
	carol = chain.PackageAddress("gno.land/r/test/carol")
)

// The v1.8.1 runner shares realm state across top-level tests.
func resetTestState() {
	regulars = avl.NewTree()
	feed = [feedLimit]feedEntry{}
	feedHead, feedCount, nextEventID = 0, 0, 0
	todayDay, todayCount = 0, 0
	todayAddrs = [todayLimit]address{}
	topByPoints, topByBestStreak, topByHospitality = leaderboard{}, leaderboard{}, leaderboard{}
	totalRegulars, totalCheckIns, totalCheers = 0, 0, 0
}

func userAt(addr address, day int64) testing.Context {
	return testing.Context{
		CurrentRealm: testing.NewUserRealm(addr),
		OriginCaller: addr,
		Time:         time.Unix(day*secondsPerDay, 0),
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

func wantStats(t *testing.T, wantRegulars, wantCheckIns, wantCheers, wantToday int64) {
	t.Helper()
	regulars, checkIns, cheers, today := Stats()
	if regulars != wantRegulars || checkIns != wantCheckIns || cheers != wantCheers || today != wantToday {
		t.Fatalf("Stats = (%d, %d, %d, %d), want (%d, %d, %d, %d)",
			regulars, checkIns, cheers, today, wantRegulars, wantCheckIns, wantCheers, wantToday)
	}
}

func getTestRegular(t *testing.T, addr address) Regular {
	t.Helper()
	profile, ok := GetRegular(addr)
	if !ok {
		t.Fatalf("missing regular %s", addr.String())
	}
	return profile
}

func wantText(t *testing.T, text, fragment string) {
	t.Helper()
	if !strings.Contains(text, fragment) {
		t.Fatalf("missing %q in rendered Markdown:\n%s", fragment, text)
	}
}

func TestCheckInHappyPath(cur realm, t *testing.T) {
	resetTestState()
	setTestContext(userAt(alice, testDay))
	if IsRegular(alice) || TitleOf(alice) != "" || EffectiveStreak(alice) != 0 {
		t.Fatalf("absent regular returned a title or active streak")
	}
	if got := CheckIn(cross(cur), "ale", "To the Hearth!"); got != "Checked in. Welcome to the Hearth!" {
		t.Fatalf("CheckIn = %q", got)
	}
	profile := getTestRegular(t, alice)
	want := Regular{
		Addr: alice, LastCheckInDay: testDay, CurrentStreak: 1, BestStreak: 1,
		TotalCheckIns: 1, InnPoints: 11, FavoriteDrink: "ale",
	}
	if profile != want || !IsRegular(alice) || TitleOf(alice) != "Wayfarer" {
		t.Fatalf("first check-in profile = %v, want %v", profile, want)
	}
	wantStats(t, 1, 1, 0, 1)
	event := feedEntry{ID: 1, Kind: "checkin", Day: testDay, Actor: alice, Drink: "ale", Note: "To the Hearth!"}
	if feedCount != 1 || recentFeed(0) != event || todayAddrs[0] != alice {
		t.Fatalf("first event or today's list is incorrect")
	}
}

func TestDuplicateAndBackdatedCheckIn(cur realm, t *testing.T) {
	resetTestState()
	setTestContext(userAt(alice, testDay))
	CheckIn(cross(cur), "mead", "First")
	before, event := getTestRegular(t, alice), recentFeed(0)
	points, streak, hospitality := topByPoints, topByBestStreak, topByHospitality

	wantAbort(t, "already checked in today", func() { CheckIn(cross(cur), "coffee", "Duplicate") })
	wantStats(t, 1, 1, 0, 1)
	setTestContext(userAt(alice, testDay-1))
	wantAbort(t, "already checked in today", func() { CheckIn(cross(cur), "tea", "Backdated") })
	wantStats(t, 1, 1, 0, 0)

	if getTestRegular(t, alice) != before || feedCount != 1 || recentFeed(0) != event ||
		todayDay != testDay || todayCount != 1 || todayAddrs[0] != alice ||
		topByPoints != points || topByBestStreak != streak || topByHospitality != hospitality {
		t.Fatalf("rejected check-in changed stored state")
	}
}

func TestStreakProgressionAndBonusCap(cur realm, t *testing.T) {
	resetTestState()
	for day := int64(1); day <= 30; day++ {
		setTestContext(userAt(alice, testDay+day-1))
		CheckIn(cross(cur), "tea", "")
		profile := getTestRegular(t, alice)
		if profile.CurrentStreak != day || profile.BestStreak != day || EffectiveStreak(alice) != day {
			t.Fatalf("day %d profile = %v", day, profile)
		}

		var wantPoints int64
		var wantTitle string
		switch day {
		case 1:
			wantPoints, wantTitle = 11, "Wayfarer"
		case 2:
			wantPoints, wantTitle = 23, "Wayfarer"
		case 3:
			wantPoints, wantTitle = 36, "Regular"
		case 7:
			wantPoints, wantTitle = 98, "Hearthkeeper"
		case 14:
			wantPoints, wantTitle = 245, "Tavern Legend"
		case 15:
			wantPoints, wantTitle = 269, "Tavern Legend"
		case 30:
			wantPoints, wantTitle = 629, "Immortal Patron"
		}
		if wantTitle != "" && (profile.InnPoints != wantPoints || TitleOf(alice) != wantTitle) {
			t.Fatalf("day %d points/title = %d/%q, want %d/%q",
				day, profile.InnPoints, TitleOf(alice), wantPoints, wantTitle)
		}
	}
	wantStats(t, 1, 30, 0, 1)
}

func TestStreakBreakPreservesBestAndTitle(cur realm, t *testing.T) {
	resetTestState()
	for day := testDay; day <= testDay+2; day++ {
		setTestContext(userAt(alice, day))
		CheckIn(cross(cur), "tea", "")
	}
	setTestContext(userAt(alice, testDay+4))
	CheckIn(cross(cur), "cider", "")
	profile := getTestRegular(t, alice)
	if profile.CurrentStreak != 1 || profile.BestStreak != 3 || TitleOf(alice) != "Regular" ||
		profile.InnPoints != 47 || profile.TotalCheckIns != 4 || profile.FavoriteDrink != "cider" {
		t.Fatalf("profile after missing a day = %v, title = %s", profile, TitleOf(alice))
	}
}

func TestEffectiveStreakDecaysWithoutWrite(cur realm, t *testing.T) {
	resetTestState()
	for day := testDay - 4; day <= testDay; day++ {
		setTestContext(userAt(alice, day))
		CheckIn(cross(cur), "tea", "")
	}
	before := getTestRegular(t, alice)
	for offset, want := range []int64{5, 5, 0} {
		setTestContext(userAt(alice, testDay+int64(offset)))
		if got := EffectiveStreak(alice); got != want {
			t.Fatalf("D+%d effective streak = %d, want %d", offset, got, want)
		}
	}
	if getTestRegular(t, alice) != before || TitleOf(alice) != "Regular" {
		t.Fatalf("read-time decay changed profile or title")
	}
	wantStats(t, 1, 5, 0, 0)
}

func TestRaiseGlassHappyPathAndGuards(cur realm, t *testing.T) {
	resetTestState()
	setTestContext(userAt(alice, testDay))
	CheckIn(cross(cur), "tea", "")
	setTestContext(userAt(bob, testDay))
	CheckIn(cross(cur), "cider", "")

	setTestContext(userAt(carol, testDay))
	wantAbort(t, "check in first", func() { RaiseGlass(cross(cur), bob, "") })
	setTestContext(userAt(alice, testDay))
	wantAbort(t, "invalid target address", func() { RaiseGlass(cross(cur), address("bad"), "") })
	wantAbort(t, "target is not a regular", func() { RaiseGlass(cross(cur), carol, "") })
	wantAbort(t, "cannot raise a glass to yourself", func() { RaiseGlass(cross(cur), alice, "") })
	wantStats(t, 2, 2, 0, 2)
	if IsRegular(carol) || feedCount != 2 {
		t.Fatalf("rejected cheer inserted a target or activity")
	}

	if got := RaiseGlass(cross(cur), bob, "Cheers!"); got != "Glass raised!" {
		t.Fatalf("RaiseGlass = %q", got)
	}
	from, to := getTestRegular(t, alice), getTestRegular(t, bob)
	if from.CheersGiven != 1 || from.LastCheerDay != testDay || from.InnPoints != 11 ||
		to.CheersReceived != 1 || to.InnPoints != 13 || to.CheersGiven != 0 {
		t.Fatalf("unexpected cheer profiles: sender %v, recipient %v", from, to)
	}
	wantStats(t, 2, 2, 1, 2)
	event := feedEntry{ID: 3, Kind: "cheers", Day: testDay, Actor: alice, Target: bob, Note: "Cheers!"}
	if recentFeed(0) != event || topByHospitality.entries[0] != (ranking{addr: bob, score: 1}) ||
		topByPoints.entries[0] != (ranking{addr: bob, score: 13}) {
		t.Fatalf("cheer feed or rankings are incorrect")
	}
	wantAbort(t, "already raised a glass today", func() { RaiseGlass(cross(cur), bob, "") })
	setTestContext(userAt(alice, testDay-1))
	wantAbort(t, "already raised a glass today", func() { RaiseGlass(cross(cur), bob, "") })
	wantStats(t, 2, 2, 1, 0)
	if getTestRegular(t, alice) != from || getTestRegular(t, bob) != to || feedCount != 3 || recentFeed(0) != event {
		t.Fatalf("rejected cheer changed state")
	}
	setTestContext(userAt(alice, testDay+1))
	RaiseGlass(cross(cur), bob, "")
	if getTestRegular(t, alice).CheersGiven != 2 || getTestRegular(t, bob).InnPoints != 15 ||
		getTestRegular(t, bob).CheersReceived != 2 {
		t.Fatalf("next-day cheer did not apply")
	}
	wantStats(t, 2, 2, 2, 0)
}

func TestSetNicknameValidation(cur realm, t *testing.T) {
	resetTestState()
	setTestContext(userAt(bob, testDay))
	wantAbort(t, "check in first", func() { SetNickname(cross(cur), "Keeper") })
	setTestContext(userAt(alice, testDay))
	CheckIn(cross(cur), "tea", "")
	SetNickname(cross(cur), "Tea Keeper")
	if getTestRegular(t, alice).Nickname != "Tea Keeper" {
		t.Fatalf("nickname was not stored")
	}
	const message = "nickname must be 1 to 24 safe characters"
	bad := []string{"", strings.Repeat("é", 25), "<b>", "|", "`", "[", "]", "(", ")", "\n", "\r", "\t", "\x7f", "\xff"}
	for _, nickname := range bad {
		wantAbort(t, message, func() { SetNickname(cross(cur), nickname) })
	}
	if getTestRegular(t, alice).Nickname != "Tea Keeper" || IsRegular(bob) {
		t.Fatalf("rejected nickname changed state")
	}
	name := strings.Repeat("🍺", 24)
	SetNickname(cross(cur), name)
	if getTestRegular(t, alice).Nickname != name {
		t.Fatalf("valid nickname at the rune and byte ceiling was not stored")
	}
	wantStats(t, 1, 1, 0, 1)
}

func TestMutatorGuardsAndCopyIsolation(cur realm, t *testing.T) {
	resetTestState()
	setTestContext(userAt(alice, testDay))
	CheckIn(cross(cur), "tea", "")
	setTestContext(userAt(bob, testDay))
	CheckIn(cross(cur), "ale", "")

	setTestContext(userAt(alice, testDay+1))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	const coins = "attached coins are not accepted"
	wantAbort(t, coins, func() { CheckIn(cross(cur), "coffee", "") })
	wantAbort(t, coins, func() { RaiseGlass(cross(cur), bob, "") })
	wantAbort(t, coins, func() { SetNickname(cross(cur), "Keeper") })

	ctx := userAt(alice, testDay+1)
	ctx.CurrentRealm = testing.NewCodeRealm("gno.land/r/test/wrapper")
	setTestContext(ctx)
	const direct = "direct user call required"
	wantAbort(t, direct, func() { CheckIn(cross(cur), "coffee", "") })
	wantAbort(t, direct, func() { RaiseGlass(cross(cur), bob, "") })
	wantAbort(t, direct, func() { SetNickname(cross(cur), "Keeper") })

	ctx.CurrentRealm = runtime.NewRealm(alice, "gno.land/e/"+alice.String()+"/run")
	setTestContext(ctx)
	wantAbort(t, direct, func() { CheckIn(cross(cur), "coffee", "") })
	wantAbort(t, direct, func() { RaiseGlass(cross(cur), bob, "") })
	wantAbort(t, direct, func() { SetNickname(cross(cur), "Keeper") })

	setTestContext(userAt(alice, testDay+1))
	snapshot := getTestRegular(t, alice)
	before := snapshot
	snapshot.Nickname = "Only in the copy"
	snapshot.InnPoints = 1000000
	snapshot.Addr = bob
	if getTestRegular(t, alice) != before || before.Nickname != "" || before.InnPoints != 11 ||
		before.LastCheckInDay != testDay || before.CheersGiven != 0 || feedCount != 2 {
		t.Fatalf("stored data changed after failed mutators or snapshot edits")
	}
	wantStats(t, 2, 2, 0, 0)
}

func TestSanitizationAndInputBounds(cur realm, t *testing.T) {
	resetTestState()
	setTestContext(userAt(alice, testDay))
	for _, drink := range []string{"whiskey", "", "Ale"} {
		wantAbort(t, "choose ale, mead, cider, tea, or coffee", func() { CheckIn(cross(cur), drink, "") })
	}
	bad := []string{
		"<script>", "one|two", "a\nb", "a\rb", "a\tb", "[link](https://x)", "`",
		"]", "(", ")", ">", "\x00", "\x7f", "\xff", strings.Repeat("a", 121), strings.Repeat("🍺", 61),
	}
	const message = "note must be at most 120 safe characters and 240 bytes"
	for _, note := range bad {
		wantAbort(t, message, func() { CheckIn(cross(cur), "mead", note) })
	}
	wantStats(t, 0, 0, 0, 0)
	note := strings.Repeat("é", 120)
	CheckIn(cross(cur), "mead", note)
	if recentFeed(0).Note != note {
		t.Fatalf("valid note at the rune and byte ceiling was not stored")
	}
	setTestContext(userAt(bob, testDay))
	CheckIn(cross(cur), "coffee", "")
	for _, note := range bad {
		wantAbort(t, message, func() { RaiseGlass(cross(cur), alice, note) })
	}
	wantStats(t, 2, 2, 0, 2)
	if feedCount != 2 || getTestRegular(t, alice).CheersReceived != 0 {
		t.Fatalf("invalid notes changed feed or cheers")
	}
}

func TestBoundedStorageAndLeaderboardTies(cur realm, t *testing.T) {
	resetTestState()
	keys := make([]string, 0, 60)
	for i := 0; i < 60; i++ {
		addr := chain.PackageAddress(ufmt.Sprintf("gno.land/r/test/patron_%d", i))
		keys = append(keys, addr.String())
		setTestContext(userAt(addr, testDay))
		CheckIn(cross(cur), "coffee", ufmt.Sprintf("Toast %d", i+1))

		if i == 24 {
			wantKeys := append([]string{}, keys...)
			sort.Strings(wantKeys)
			wantTieBoards(t, wantKeys)
		}
	}

	if feedCount != 50 || len(feed) != 50 || len(todayAddrs) != 50 {
		t.Fatalf("bounded storage has incorrect sizes")
	}
	for i := 0; i < 50; i++ {
		event := recentFeed(i)
		wantID := 60 - i
		if event.ID != int64(wantID) || event.Note != ufmt.Sprintf("Toast %d", wantID) ||
			todayAddrs[i].String() != keys[i] {
			t.Fatalf("feed or today list position %d is incorrect", i)
		}
	}
	wantStats(t, 60, 60, 0, 60)
	home, hearth := Render(""), Render("hearth")
	wantText(t, home, "Showing the first 50 of 60")
	if strings.Count(home, " | Check-in |") != 10 || strings.Count(hearth, " | Check-in |") != 50 ||
		strings.Index(hearth, "Toast 60") >= strings.Index(hearth, "Toast 11") {
		t.Fatalf("rendered feed limits or order are incorrect")
	}

	sort.Strings(keys)
	wantTieBoards(t, keys)
	last := address(keys[len(keys)-1])
	setTestContext(userAt(last, testDay+1))
	wantStats(t, 60, 60, 0, 0)
	wantText(t, Render(""), "No one has checked in today.")
	CheckIn(cross(cur), "ale", "")
	wantStats(t, 60, 61, 0, 1)
	if todayDay != testDay+1 || todayAddrs[0] != last || todayAddrs[1] != address("") {
		t.Fatalf("today list did not reset on the first check-in")
	}
	if topByPoints.entries[0] != (ranking{addr: last, score: 23}) ||
		topByBestStreak.entries[0] != (ranking{addr: last, score: 2, lastCheckInDay: testDay + 1, currentStreak: 2}) {
		t.Fatalf("a regular outside the top 20 did not climb the rankings")
	}

	recipient := address(keys[len(keys)-2])
	RaiseGlass(cross(cur), recipient, "")
	if topByHospitality.entries[0] != (ranking{addr: recipient, score: 1}) ||
		topByPoints.entries[1] != (ranking{addr: recipient, score: 13}) {
		t.Fatalf("cheer did not move an uncached regular into the rankings")
	}
	wantLast := []string{keys[17], keys[18], keys[18]}
	for i, board := range []*leaderboard{&topByPoints, &topByBestStreak, &topByHospitality} {
		if board.count != 20 || board.entries[19].addr.String() != wantLast[i] {
			t.Fatalf("leaderboard eviction was incorrect")
		}
	}
}

func wantTieBoards(t *testing.T, sorted []string) {
	t.Helper()
	scores := []int64{11, 1, 0}
	for i, board := range []*leaderboard{&topByPoints, &topByBestStreak, &topByHospitality} {
		if board.count != 20 {
			t.Fatalf("leaderboard %d count = %d, want 20", i, board.count)
		}
		for rank := 0; rank < board.count; rank++ {
			want := ranking{addr: address(sorted[rank]), score: scores[i]}
			if board == &topByBestStreak {
				want.lastCheckInDay, want.currentStreak = testDay, 1
			}
			if board.entries[rank] != want {
				t.Fatalf("leaderboard %d rank %d = %v, want %v", i, rank+1, board.entries[rank], want)
			}
		}
	}
}

func TestRenderRoutesAndFallbacks(cur realm, t *testing.T) {
	resetTestState()
	setTestContext(userAt(alice, testDay))
	for _, populated := range []bool{false, true} {
		if populated {
			CheckIn(cross(cur), "tea", "*Tea* & toast")
			SetNickname(cross(cur), "*Tea* Keeper")
			setTestContext(userAt(bob, testDay))
			CheckIn(cross(cur), "ale", "")
			RaiseGlass(cross(cur), alice, "Cheers")
		}

		home, leaderboard, feedPage, guide := Render(""), Render("leaderboard"), Render("hearth"), Render("guide")
		if Render("/") != home {
			t.Fatalf("slash and empty home routes differ")
		}
		wantText(t, home, "# The Hearth")
		wantText(t, home, webPath+"$help&func=CheckIn&drink=tea")
		wantText(t, home, webPath+"$help&func=RaiseGlass")
		wantText(t, leaderboard, "## Inn Points")
		wantText(t, leaderboard, "## Best Streak")
		wantText(t, leaderboard, "## Hospitality")
		wantText(t, feedPage, "# Hearth Feed")
		wantText(t, guide, "# How to Join")
		wantText(t, guide, "gnokey maketx call")
		wantText(t, guide, "tavern_quests")

		profile := Render("regular/" + alice.String())
		if populated {
			wantText(t, home, "**Checked In Today:** 2")
			wantText(t, home, profileLink(alice))
			wantText(t, leaderboard, "Active Streak")
			wantText(t, feedPage, "Raised a glass")
			wantText(t, feedPage, "\\*Tea\\*")
			wantText(t, profile, "# Regular Profile")
			wantText(t, profile, "\\*Tea\\* Keeper")
			wantText(t, profile, "- Active Streak: 1")
			wantText(t, profile, "- Inn Points: 13")
			wantText(t, profile, webPath+"$help&func=RaiseGlass&target="+alice.String())
		} else {
			wantText(t, home, "No one has checked in today.")
			wantText(t, leaderboard, "No regulars yet.")
			wantText(t, feedPage, "No activity yet.")
			wantText(t, profile, "# Not found")
		}

		badChecksum := alice.String()[:39] + "q"
		if badChecksum == alice.String() {
			badChecksum = alice.String()[:39] + "p"
		}
		for _, path := range []string{
			"regular/notanaddr", "regular/" + badChecksum, "regular/" + carol.String(),
			"regular/" + alice.String() + "/extra", "unknown/path", "<script>", strings.Repeat("x", 1024),
		} {
			fallback := Render(path)
			wantText(t, fallback, "# Not found")
			wantText(t, fallback, "[Return to the Hearth]("+webPath+")")
			if strings.Contains(fallback, path) {
				t.Fatalf("fallback echoed the requested path")
			}
		}
	}

	setTestContext(userAt(alice, testDay+2))
	wantText(t, Render("regular/"+alice.String()), "- Active Streak: 0")
	wantText(t, Render("leaderboard"), "| "+profileLink(alice)+" | 1 | Wayfarer | 0 |")
}

func TestClockGuardsAndUTCMidnight(cur realm, t *testing.T) {
	resetTestState()
	for _, day := range []int64{0, -1} {
		setTestContext(userAt(alice, day))
		wantAbort(t, "invalid block day", func() { CheckIn(cross(cur), "tea", "") })
	}
	wantStats(t, 0, 0, 0, 0)

	ctx := userAt(alice, testDay)
	ctx.Time = time.Unix((testDay+1)*secondsPerDay-1, 0)
	setTestContext(ctx)
	CheckIn(cross(cur), "tea", "")
	setTestContext(userAt(alice, testDay+1))
	CheckIn(cross(cur), "tea", "")
	if profile := getTestRegular(t, alice); profile.CurrentStreak != 2 ||
		profile.InnPoints != 23 || profile.LastCheckInDay != testDay+1 {
		t.Fatalf("midnight check-in profile = %v", profile)
	}
	setTestContext(userAt(bob, testDay+1))
	CheckIn(cross(cur), "ale", "")
	setTestContext(userAt(alice, 0))
	wantAbort(t, "invalid block day", func() { RaiseGlass(cross(cur), bob, "") })
	wantStats(t, 2, 3, 0, 0)
}
