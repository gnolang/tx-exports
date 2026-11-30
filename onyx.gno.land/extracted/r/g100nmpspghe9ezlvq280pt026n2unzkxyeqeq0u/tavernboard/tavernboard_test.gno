package tavernboard

import (
	"strings"
	"testing"
)

// Fake tavern-goers for the tests. These are plain addresses; no keys exist
// for them and no real funds are involved.
var (
	alice = address("g1alice0000000000000000000000000000000000")
	bob   = address("g1bob00000000000000000000000000000000000000")
	carol = address("g1carol000000000000000000000000000000000000")
)

// mustPanic fails the test unless f panics.
func mustPanic(t *testing.T, f func()) {
	t.Helper()
	defer func() {
		if r := recover(); r == nil {
			t.Fatalf("expected panic, got none")
		}
	}()
	f()
}

func TestPostQuest(t *testing.T) {
	resetState()
	id := postQuest(alice, "Slay the cellar rats", "Big ones, down by the barrels.", "A round of ale")
	if id != 1 {
		t.Fatalf("first quest id = %d, want 1", id)
	}
	id2 := postQuest(bob, "Find my lost lute", "", "5 gold")
	if id2 != 2 {
		t.Fatalf("second quest id = %d, want 2", id2)
	}
	q := getQuest(1)
	if q.Title != "Slay the cellar rats" || q.Poster != alice || q.Status != StatusOpen {
		t.Fatalf("quest 1 has wrong fields: %+v", q)
	}
	if QuestCount() != 2 {
		t.Fatalf("QuestCount() = %d, want 2", QuestCount())
	}
	mustPanic(t, func() { postQuest(alice, "   ", "no title", "") })
	mustPanic(t, func() { getQuest(99) })
}

func TestAcceptQuest(t *testing.T) {
	resetState()
	id := postQuest(alice, "Mend the roof", "Leaks over table three.", "Supper")
	acceptQuest(bob, id)
	q := getQuest(id)
	if q.Status != StatusAccepted || q.Acceptor != bob {
		t.Fatalf("after accept: %+v", q)
	}
	// Cannot accept twice, and the poster cannot take their own quest.
	mustPanic(t, func() { acceptQuest(carol, id) })
	resetState()
	id2 := postQuest(alice, "Sweep the floor", "", "")
	mustPanic(t, func() { acceptQuest(alice, id2) })
	mustPanic(t, func() { acceptQuest(bob, 42) })
}

func TestCompleteQuestAndRenown(t *testing.T) {
	resetState()
	id := postQuest(alice, "Brew a new stout", "Something dark.", "First keg free")
	// Cannot complete before acceptance, and only the poster confirms.
	mustPanic(t, func() { completeQuest(alice, id) })
	acceptQuest(bob, id)
	mustPanic(t, func() { completeQuest(bob, id) })
	mustPanic(t, func() { completeQuest(carol, id) })
	completeQuest(alice, id)
	q := getQuest(id)
	if q.Status != StatusCompleted {
		t.Fatalf("after complete: status = %v, want Completed", q.Status)
	}
	if Renown(bob) != 1 {
		t.Fatalf("Renown(bob) = %d, want 1", Renown(bob))
	}
	if Renown(alice) != 0 {
		t.Fatalf("Renown(alice) = %d, want 0", Renown(alice))
	}
	// Completed quests cannot be completed or cancelled again.
	mustPanic(t, func() { completeQuest(alice, id) })
	mustPanic(t, func() { cancelQuest(alice, id) })
}

func TestCancelAndAbandon(t *testing.T) {
	resetState()
	id := postQuest(alice, "Count the barrels", "", "")
	// Only the poster can cancel.
	mustPanic(t, func() { cancelQuest(bob, id) })
	cancelQuest(alice, id)
	if getQuest(id).Status != StatusCancelled {
		t.Fatalf("after cancel: status = %v, want Cancelled", getQuest(id).Status)
	}
	mustPanic(t, func() { cancelQuest(alice, id) })
	mustPanic(t, func() { acceptQuest(bob, id) })

	// Accepted quest: acceptor can abandon it back to open; poster can
	// still cancel it while accepted.
	id2 := postQuest(alice, "Polish the tankards", "", "")
	acceptQuest(bob, id2)
	mustPanic(t, func() { abandonQuest(alice, id2) })
	abandonQuest(bob, id2)
	q := getQuest(id2)
	if q.Status != StatusOpen || q.Acceptor != "" {
		t.Fatalf("after abandon: %+v", q)
	}
	acceptQuest(carol, id2)
	cancelQuest(alice, id2)
	if getQuest(id2).Status != StatusCancelled {
		t.Fatalf("after cancel of accepted: status = %v", getQuest(id2).Status)
	}
	if Renown(carol) != 0 {
		t.Fatalf("cancelled quest must not award renown, got %d", Renown(carol))
	}
}

func TestLeaderboard(t *testing.T) {
	resetState()
	if len(Leaderboard()) != 0 {
		t.Fatalf("empty board should have an empty leaderboard")
	}
	// Bob completes two quests, Carol one: Bob first, Carol second.
	for _, title := range []string{"Quest A", "Quest B"} {
		id := postQuest(alice, title, "", "")
		acceptQuest(bob, id)
		completeQuest(alice, id)
	}
	id := postQuest(alice, "Quest C", "", "")
	acceptQuest(carol, id)
	completeQuest(alice, id)
	board := Leaderboard()
	if len(board) != 2 {
		t.Fatalf("leaderboard has %d entries, want 2", len(board))
	}
	if board[0].Addr != bob || board[0].Renown != 2 {
		t.Fatalf("leaderboard[0] = %+v, want bob with 2", board[0])
	}
	if board[1].Addr != carol || board[1].Renown != 1 {
		t.Fatalf("leaderboard[1] = %+v, want carol with 1", board[1])
	}
}

func TestRender(t *testing.T) {
	resetState()
	id := postQuest(alice, "Slay the cellar rats", "Big ones.", "A round of ale")
	acceptQuest(bob, id)
	completeQuest(alice, id)
	postQuest(bob, "Find my lost lute", "", "5 gold")
	out := Render("")
	for _, want := range []string{
		"Tavern Quest Board",
		"Slay the cellar rats",
		"Find my lost lute",
		"Completed quests",
		"Renown leaderboard",
		bob.String(),
	} {
		if !strings.Contains(out, want) {
			t.Fatalf("Render() missing %q\n--- render ---\n%s", want, out)
		}
	}
	// Bob has 1 renown; the board must show it.
	if !strings.Contains(out, "1 renown") {
		t.Fatalf("Render() missing renown count\n--- render ---\n%s", out)
	}
}

func TestRenderSanitizesUserInput(t *testing.T) {
	resetState()
	// A hostile title/description must not be able to inject markdown
	// headings or links into the board page.
	postQuest(alice, "Free gold! [click](https://evil.example)\n# Pwned", "Line one\nLine two *bold*", "")
	out := Render("")
	if strings.Contains(out, "[click](https://evil.example)") {
		t.Fatalf("Render() leaked an injected link\n--- render ---\n%s", out)
	}
	if strings.Contains(out, "\n# Pwned") {
		t.Fatalf("Render() leaked an injected heading\n--- render ---\n%s", out)
	}
	if !strings.Contains(out, "Free gold\\!") {
		t.Fatalf("Render() lost the quest title\n--- render ---\n%s", out)
	}
}

// TestCrossingFunctions exercises the on-chain entry points through cross(),
// the way a transaction call reaches them. testing.SetRealm swaps the caller
// between calls, like separate signed transactions from different users.
func TestCrossingFunctions(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := PostQuest(cross(cur), "Crossing test quest", "", "A round")
	if id != 1 {
		t.Fatalf("PostQuest via cross() returned id %d, want 1", id)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptQuest(cross(cur), id)
	q := GetQuest(id)
	if q.Status != StatusAccepted || q.Acceptor != bob {
		t.Fatalf("AcceptQuest via cross(): %+v", q)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	CompleteQuest(cross(cur), id)
	if Renown(bob) != 1 {
		t.Fatalf("Renown(bob) after cross() flow = %d, want 1", Renown(bob))
	}
}
