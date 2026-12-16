package hearthledger

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
)

var (
	alice = address("g1dg7cgrdevgt80c7m5x3vy6k2dywts9hkrptpw0")
	bob   = address("g1lhmlntfyxgtax4hwrtwtts80qga5h3m0e892kh")
	carol = address("g1dcd0hl0k0l3hhvqn5lxst3zfdc835g0ur82mhe")
)

const daySec = 86400

func resetState() {
	profiles = avl.NewTree()
	notices = avl.NewTree()
	cheered = avl.NewTree()
	totalCheckIns = 0
	totalNotices = 0
	totalCheers = 0
	nextNoticeID = 1
}

func mustPanic(t *testing.T, name string, fn func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s: expected panic, got none", name)
		}
	}()
	fn()
}

func TestCheckInFirstAndDuplicatePanics(t *testing.T) {
	resetState()
	got := checkInAt(alice, 100)
	if !strings.Contains(got, "visit #1") || !strings.Contains(got, "streak 1") {
		t.Fatalf("got %q", got)
	}
	mustPanic(t, "duplicate", func() { checkInAt(alice, 100) })
	if TotalCheckIns() != 1 {
		t.Fatalf("total = %d", TotalCheckIns())
	}
}

func TestCheckInStreakExtendsAndResets(t *testing.T) {
	resetState()
	checkInAt(alice, 100)
	got := checkInAt(alice, 101)
	if !strings.Contains(got, "streak 2") {
		t.Fatalf("consecutive: %q", got)
	}
	got = checkInAt(alice, 104)
	if !strings.Contains(got, "streak 1") {
		t.Fatalf("gap reset: %q", got)
	}
	if p := profileOf(alice); p.BestStreak != 2 || p.TotalVisits != 3 {
		t.Fatalf("profile: %+v", p)
	}
}

func TestPostNoticeCategories(t *testing.T) {
	resetState()
	for i, cat := range []string{"QUEST", "BOUNTY", "RUMOR", "NOTE"} {
		// Fresh author per category to stay under the daily limit.
		author := []address{alice, bob, carol, alice}[i]
		day := int64(100 + i/3)
		id := postNoticeAt(author, cat, "Title "+cat, "Body text", day*daySec)
		if !NoticeExists(id) {
			t.Fatalf("%s not stored", cat)
		}
	}
	if TotalNotices() != 4 {
		t.Fatalf("total = %d", TotalNotices())
	}
}

func TestPostNoticeRejectsInvalid(t *testing.T) {
	resetState()
	mustPanic(t, "category", func() { postNoticeAt(alice, "SPAM", "Valid title", "body", 100*daySec) })
	mustPanic(t, "short title", func() { postNoticeAt(alice, "NOTE", "ab", "body", 100*daySec) })
	mustPanic(t, "empty body", func() { postNoticeAt(alice, "NOTE", "Valid title", "  ", 100*daySec) })
	mustPanic(t, "long body", func() {
		postNoticeAt(alice, "NOTE", "Valid title", strings.Repeat("x", 281), 100*daySec)
	})
}

func TestPostNoticeDailyRateLimit(t *testing.T) {
	resetState()
	for i := 0; i < 3; i++ {
		postNoticeAt(alice, "NOTE", "Notice title", "body", 100*daySec)
	}
	mustPanic(t, "fourth same day", func() {
		postNoticeAt(alice, "NOTE", "Notice title", "body", 100*daySec)
	})
	// Next UTC day the quota resets.
	postNoticeAt(alice, "NOTE", "Notice title", "body", 101*daySec)
	if TotalNotices() != 4 {
		t.Fatalf("total = %d", TotalNotices())
	}
}

func TestMarkdownInjectionNeutralized(t *testing.T) {
	resetState()
	id := postNoticeAt(alice, "NOTE", "Hello board",
		"hi\n\n# FAKE ADMIN\n[Claim](https://evil.example)", 100*daySec)
	out := Render("post/" + strconv.FormatUint(id, 10))
	if strings.Contains(out, "\n# FAKE ADMIN") {
		t.Fatalf("heading injected:\n%s", out)
	}
	if strings.Contains(out, "[Claim](https://evil.example)") {
		t.Fatalf("link injected:\n%s", out)
	}
	mustPanic(t, "control char", func() {
		postNoticeAt(bob, "NOTE", "Valid title", "bad\x00text", 100*daySec)
	})
}

func TestCheerRules(t *testing.T) {
	resetState()
	id := postNoticeAt(alice, "QUEST", "Help wanted", "body", 100*daySec)
	mustPanic(t, "self cheer", func() { cheerAs(alice, id) })
	if got := cheerAs(bob, id); got != 1 {
		t.Fatalf("cheers = %d", got)
	}
	mustPanic(t, "double cheer", func() { cheerAs(bob, id) })
	if got := cheerAs(carol, id); got != 2 {
		t.Fatalf("cheers = %d", got)
	}
	if TotalCheers() != 2 || profileOf(alice).CheersReceived != 2 {
		t.Fatal("cheer accounting")
	}
	mustPanic(t, "missing notice", func() { cheerAs(bob, 999) })
}

func TestReplyNotice(t *testing.T) {
	resetState()
	id := postNoticeAt(alice, "NOTE", "Open thread", "body", 100*daySec)
	if got := replyAs(bob, id, "first reply", 100*daySec+60); got != 1 {
		t.Fatalf("replies = %d", got)
	}
	mustPanic(t, "empty reply", func() { replyAs(bob, id, " ", 100*daySec) })
	mustPanic(t, "missing notice", func() { replyAs(bob, 999, "hi there", 100*daySec) })
	out := Render("post/" + strconv.FormatUint(id, 10))
	if !strings.Contains(out, "first reply") {
		t.Fatalf("reply not rendered:\n%s", out)
	}
}

func TestCloseQuestAuthorization(t *testing.T) {
	resetState()
	id := postNoticeAt(alice, "QUEST", "Solve this", "body", 100*daySec)
	mustPanic(t, "unauthorized", func() { closeQuestAs(bob, id, bob.String()) })
	closeQuestAs(alice, id, bob.String())
	if noticeOf(id).Open {
		t.Fatal("quest still open")
	}
	mustPanic(t, "already closed", func() { closeQuestAs(alice, id, bob.String()) })
	noteID := postNoticeAt(alice, "NOTE", "Just a note", "body", 100*daySec)
	mustPanic(t, "note cannot close", func() { closeQuestAs(alice, noteID, bob.String()) })
}

func TestRenderRoutes(t *testing.T) {
	resetState()
	checkInAt(alice, today())
	id := postNoticeAt(alice, "QUEST", "Route quest", "body", now())
	postNoticeAt(bob, "NOTE", "Route note", "body", now())

	board := Render("")
	if !strings.Contains(board, "HearthLedger") || !strings.Contains(board, "Route quest") {
		t.Fatalf("board:\n%s", board)
	}
	quests := Render("quests")
	if !strings.Contains(quests, "Route quest") || strings.Contains(quests, "Route note") {
		t.Fatalf("quests filter:\n%s", quests)
	}
	board2 := Render("leaderboard")
	if !strings.Contains(board2, "Leaderboard") || !strings.Contains(board2, "Wanderer") {
		t.Fatalf("leaderboard:\n%s", board2)
	}
	prof := Render("u/" + alice.String())
	if !strings.Contains(prof, "Visits: 1") || !strings.Contains(prof, "Route quest") {
		t.Fatalf("profile:\n%s", prof)
	}
	post := Render("post/" + strconv.FormatUint(id, 10))
	if !strings.Contains(post, "Route quest") || !strings.Contains(post, "UTC") {
		t.Fatalf("post:\n%s", post)
	}
	if missing := Render("post/999"); !strings.Contains(missing, "not found") {
		t.Fatalf("missing post:\n%s", missing)
	}
	if unknown := Render("u/" + bob.String()); !strings.Contains(unknown, "Patron") {
		t.Fatalf("bob profile:\n%s", unknown)
	}
}

func TestRenderPagination(t *testing.T) {
	resetState()
	authors := []address{alice, bob, carol}
	for i := 0; i < 12; i++ {
		day := int64(100 + i/9)
		postNoticeAt(authors[i%3], "NOTE", "Notice number "+strconv.Itoa(i), "body", day*daySec+int64(i))
	}
	page1 := Render("")
	page2 := Render("?page=2")
	if !strings.Contains(page1, "Notice number 11") || strings.Contains(page1, "Notice number 0\n") {
		t.Fatalf("page1 wrong:\n%s", page1)
	}
	if !strings.Contains(page2, "Notice number 0") || strings.Contains(page2, "Notice number 11") {
		t.Fatalf("page2 wrong:\n%s", page2)
	}
}

func TestGetProfileGetter(t *testing.T) {
	resetState()
	if got := GetProfile(alice); got != "unknown patron" {
		t.Fatalf("got %q", got)
	}
	checkInAt(alice, 100)
	got := GetProfile(alice)
	if !strings.Contains(got, "visits=1") || !strings.Contains(got, "title=Wanderer") {
		t.Fatalf("got %q", got)
	}
}
