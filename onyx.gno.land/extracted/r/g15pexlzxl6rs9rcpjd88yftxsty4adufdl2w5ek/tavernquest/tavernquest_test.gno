package tavernquest

import (
	"strings"
	"testing"
)

// Test players: dedicated throwaway testnet accounts created for this
// project (public addresses only; the keys are never funded except the
// deployer, alice).
var (
	alice = address("g15pexlzxl6rs9rcpjd88yftxsty4adufdl2w5ek")
	bob   = address("g1cgyvrvsr0hc05r8mgzem5keueydmls6hh6gaqt")
	carol = address("g1aslqgyl85dlfv34zkfcfce4ah46yx7d3jn4vmh")
)

func resetState() {
	gnomes = map[address]*Gnome{}
	nameIndex = map[string]address{}
	joinOrder = nil
	quests = map[int]*Quest{}
	questSeq = 0
	wall = nil
	totalOrders = 0
	totalQuestsOK = 0
}

// NOTE: testing.SetRealm must be called directly in the test function
// body — it mutates the test frame's realm in place.

// mustPanic asserts that f aborts. Crossing functions surface panics as
// aborts, which plain recover() cannot catch; revive() is the test-mode
// tool for this.
func mustPanic(t *testing.T, what string, f func()) {
	t.Helper()
	if r := revive(f); r == nil {
		t.Fatalf("expected abort: %s", what)
	}
}

func TestRegister(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	msg := Register(cross(cur), "Bram")
	if !strings.Contains(msg, "Bram") {
		t.Fatalf("welcome message does not name the gnome: %q", msg)
	}
	if GnomeCount() != 1 {
		t.Fatalf("GnomeCount = %d, want 1", GnomeCount())
	}
	if p := Profile(alice); !strings.Contains(p, "Bram") || !strings.Contains(p, "Mugs 15") {
		t.Fatalf("profile wrong: %q", p)
	}
	// One gnome per address.
	mustPanic(t, "second gnome for same address", func() {
		Register(cross(cur), "Other")
	})
	// Invalid names (bob is unregistered at this point).
	for _, bad := range []string{"ab", "SeventeenCharsLong", "Bad!Name", "with|pipe", "", " lead"} {
		testing.SetRealm(testing.NewUserRealm(bob))
		mustPanic(t, "invalid name "+bad, func() {
			Register(cross(cur), bad)
		})
	}
	// Name uniqueness is case-insensitive.
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "name already taken (different case)", func() {
		Register(cross(cur), "bram")
	})
	Register(cross(cur), "Zed")
	if GnomeCount() != 2 {
		t.Fatalf("GnomeCount = %d, want 2", GnomeCount())
	}
	if p := Profile(address("g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq2rq73q")); !strings.Contains(p, "No gnome") {
		t.Fatalf("unknown profile wrong: %q", p)
	}
}

func TestOrder(cur realm, t *testing.T) {
	resetState()
	// Unregistered callers cannot order.
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, "order before register", func() {
		Order(cross(cur), 1)
	})
	Register(cross(cur), "Bram")
	// Firefly Tea costs 2 of the 15 welcome Mugs.
	msg := Order(cross(cur), 1)
	if !strings.Contains(msg, "Firefly Tea") {
		t.Fatalf("order message wrong: %q", msg)
	}
	if p := Profile(alice); !strings.Contains(p, "Mugs 13") || !strings.Contains(p, "XP 1") {
		t.Fatalf("profile after order wrong: %q", p)
	}
	// Bad item IDs.
	mustPanic(t, "item 0", func() { Order(cross(cur), 0) })
	mustPanic(t, "item 99", func() { Order(cross(cur), 99) })
	// Drain the tab: Dragon-Pepper Soup (9) + Ember Ale (4) = 13.
	Order(cross(cur), 6)
	Order(cross(cur), 3)
	if p := Profile(alice); !strings.Contains(p, "Mugs 0") {
		t.Fatalf("expected empty tab: %q", p)
	}
	mustPanic(t, "order with empty tab", func() { Order(cross(cur), 1) })
}

func TestQuestLifecycle(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "Bram")
	testing.SetRealm(testing.NewUserRealm(bob))
	Register(cross(cur), "Zed")

	// Alice posts a quest for 10 Mugs: escrow leaves her with 5.
	testing.SetRealm(testing.NewUserRealm(alice))
	msg := PostQuest(cross(cur), "Fetch moonberries from the old mill", 10)
	if !strings.Contains(msg, "Quest #1") {
		t.Fatalf("post message wrong: %q", msg)
	}
	if p := Profile(alice); !strings.Contains(p, "Mugs 5") {
		t.Fatalf("escrow not deducted: %q", p)
	}
	// The poster cannot accept their own quest.
	mustPanic(t, "accept own quest", func() { AcceptQuest(cross(cur), 1) })
	// Bob accepts.
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptQuest(cross(cur), 1)
	// Bob cannot confirm completion — only the poster can.
	mustPanic(t, "complete by adventurer", func() { CompleteQuest(cross(cur), 1) })
	// Alice confirms: bob gets 10 Mugs (15 + 10 = 25) and 10 + 10/5 = 12 XP.
	testing.SetRealm(testing.NewUserRealm(alice))
	msg = CompleteQuest(cross(cur), 1)
	if !strings.Contains(msg, "complete") {
		t.Fatalf("complete message wrong: %q", msg)
	}
	if p := Profile(bob); !strings.Contains(p, "Mugs 25") || !strings.Contains(p, "XP 12") ||
		!strings.Contains(p, "quests done 1") {
		t.Fatalf("adventurer not paid correctly: %q", p)
	}
	if p := Profile(alice); !strings.Contains(p, "XP 3") {
		t.Fatalf("poster XP wrong: %q", p)
	}
	// A completed quest cannot be completed or accepted again.
	mustPanic(t, "complete twice", func() { CompleteQuest(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "accept done quest", func() { AcceptQuest(cross(cur), 1) })
	if !strings.Contains(QuestBoard(), "DONE by Zed") {
		t.Fatalf("board does not show completion: %q", QuestBoard())
	}
}

func TestQuestCancelAndValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "Bram")
	testing.SetRealm(testing.NewUserRealm(bob))
	Register(cross(cur), "Zed")

	testing.SetRealm(testing.NewUserRealm(alice))
	// Reward bounds.
	mustPanic(t, "reward too small", func() { PostQuest(cross(cur), "A perfectly fine title", 4) })
	mustPanic(t, "reward too large", func() { PostQuest(cross(cur), "A perfectly fine title", 101) })
	// Title too short.
	mustPanic(t, "title too short", func() { PostQuest(cross(cur), "Hi", 10) })
	// Reward above balance.
	mustPanic(t, "reward above balance", func() { PostQuest(cross(cur), "A perfectly fine title", 16) })

	PostQuest(cross(cur), "Sweep the tavern cellar", 10)
	if p := Profile(alice); !strings.Contains(p, "Mugs 5") {
		t.Fatalf("escrow not deducted: %q", p)
	}
	// Bob cannot cancel alice's quest.
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "cancel by non-poster", func() { CancelQuest(cross(cur), 1) })
	// Alice cancels: full refund.
	testing.SetRealm(testing.NewUserRealm(alice))
	CancelQuest(cross(cur), 1)
	if p := Profile(alice); !strings.Contains(p, "Mugs 15") {
		t.Fatalf("escrow not refunded: %q", p)
	}
	// An accepted quest can no longer be cancelled.
	PostQuest(cross(cur), "Polish the copper mugs", 5)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptQuest(cross(cur), 2)
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, "cancel accepted quest", func() { CancelQuest(cross(cur), 2) })
	// Unknown quest IDs.
	mustPanic(t, "accept unknown quest", func() { AcceptQuest(cross(cur), 77) })
}

func TestWallAndLeaderboard(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "Bram")
	testing.SetRealm(testing.NewUserRealm(bob))
	Register(cross(cur), "Zed")
	testing.SetRealm(testing.NewUserRealm(carol))
	Register(cross(cur), "Pip")

	// Bob completes a quest from alice -> 12 XP, top of the board.
	testing.SetRealm(testing.NewUserRealm(alice))
	PostQuest(cross(cur), "Fetch moonberries from the old mill", 10)
	testing.SetRealm(testing.NewUserRealm(bob))
	AcceptQuest(cross(cur), 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	CompleteQuest(cross(cur), 1)

	lb := Leaderboard()
	bobPos := strings.Index(lb, "Zed")
	alicePos := strings.Index(lb, "Bram")
	if bobPos < 0 || alicePos < 0 || bobPos > alicePos {
		t.Fatalf("leaderboard order wrong:\n%s", lb)
	}

	// Notes: markdown control characters are stripped on the way in.
	testing.SetRealm(testing.NewUserRealm(carol))
	LeaveNote(cross(cur), "Best **mead** in the valley | really")
	rendered := Render("wall")
	if !strings.Contains(rendered, "Best mead in the valley") || strings.Contains(rendered, "**mead**") {
		t.Fatalf("wall note not sanitized/rendered: %q", rendered)
	}
	mustPanic(t, "empty note", func() { LeaveNote(cross(cur), "   ") })

	// Render pages exist and carry the tavern name.
	for _, page := range []string{"", "menu", "quests", "board", "wall"} {
		if out := Render(page); !strings.Contains(out, "TavernQuest") {
			t.Fatalf("Render(%q) missing tavern name", page)
		}
	}
	if !strings.Contains(Render(""), "How to play") {
		t.Fatalf("home page missing how-to-play section")
	}
	if !strings.Contains(TavernStats(), "Gnomes registered: 3") {
		t.Fatalf("stats wrong: %q", TavernStats())
	}
}
