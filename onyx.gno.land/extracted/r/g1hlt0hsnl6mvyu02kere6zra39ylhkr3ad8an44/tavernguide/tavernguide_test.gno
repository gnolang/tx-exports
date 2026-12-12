package tavernguide

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
)

func reset() {
	entries = avl.NewTree()
	ratings = avl.NewTree()
	paths = avl.NewTree()
	nextID = 1
}

func mustPanic(cur realm, t *testing.T, substr string, fn func()) {
	t.Helper()
	uassert.AbortsContains(t, cur, substr, fn)
}

func TestRegisterAndGet(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))

	id := RegisterRealm(cross(cur), "Tavern Guide", "gno.land/r/alice/tavernguide", CategoryTool, "Directory of realms")
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, EntryCount())

	e := GetEntry(id)
	uassert.Equal(t, "Tavern Guide", e.Name)
	uassert.Equal(t, alice, e.Owner)
	uassert.Equal(t, 0, AverageX100(id))
	uassert.Equal(t, 300, SmoothedScoreX100(id)) // prior only
}

func TestRegisterValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))

	mustPanic(cur, t, "name must be", func() {
		RegisterRealm(cross(cur), "ab", "gno.land/r/alice/x", CategoryTool, "")
	})
	mustPanic(cur, t, "realm path must start", func() {
		RegisterRealm(cross(cur), "Good Name", "https://example.com", CategoryTool, "")
	})
	mustPanic(cur, t, "unknown category", func() {
		RegisterRealm(cross(cur), "Good Name", "gno.land/r/alice/x", "music", "")
	})
	mustPanic(cur, t, "description too long", func() {
		RegisterRealm(cross(cur), "Good Name", "gno.land/r/alice/x", CategoryTool, strings.Repeat("x", 501))
	})

	RegisterRealm(cross(cur), "Good Name", "gno.land/r/alice/x", CategoryTool, "")
	mustPanic(cur, t, "already registered", func() {
		RegisterRealm(cross(cur), "Other Name", "gno.land/r/alice/x", CategoryGame, "")
	})
}

func TestRateAndRerate(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterRealm(cross(cur), "Realm One", "gno.land/r/alice/one", CategoryGame, "")

	// Owner cannot rate own entry.
	mustPanic(cur, t, "owners cannot rate", func() {
		Rate(cross(cur), id, 5, "mine is best")
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	Rate(cross(cur), id, 4, "solid game")
	uassert.Equal(t, 400, AverageX100(id))
	uassert.Equal(t, 1, GetEntry(id).RatingCount)
	uassert.Equal(t, 1, GetEntry(id).ReviewCount)

	// Re-rate replaces, does not stack.
	Rate(cross(cur), id, 2, "")
	uassert.Equal(t, 200, AverageX100(id))
	uassert.Equal(t, 1, GetEntry(id).RatingCount)
	uassert.Equal(t, 0, GetEntry(id).ReviewCount)

	testing.SetRealm(testing.NewUserRealm(carol))
	Rate(cross(cur), id, 5, "loved it")
	uassert.Equal(t, 350, AverageX100(id))
	uassert.Equal(t, 2, GetEntry(id).RatingCount)

	mustPanic(cur, t, "stars must be", func() {
		Rate(cross(cur), id, 6, "")
	})
	mustPanic(cur, t, "entry not found", func() {
		Rate(cross(cur), 999, 5, "")
	})
}

func TestRemoveRating(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterRealm(cross(cur), "Realm One", "gno.land/r/alice/one", CategoryGame, "")

	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(cur, t, "you have not rated", func() {
		RemoveRating(cross(cur), id)
	})
	Rate(cross(cur), id, 3, "ok")
	RemoveRating(cross(cur), id)
	uassert.Equal(t, 0, GetEntry(id).RatingCount)
	uassert.Equal(t, 0, AverageX100(id))
	uassert.Equal(t, 0, len(RatingsOf(id)))
}

func TestUpdateEntryOwnerOnly(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterRealm(cross(cur), "Realm One", "gno.land/r/alice/one", CategoryGame, "old")

	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(cur, t, "only the entry owner", func() {
		UpdateEntry(cross(cur), id, CategoryTool, "hijack")
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	UpdateEntry(cross(cur), id, CategoryTool, "new description")
	uassert.Equal(t, CategoryTool, GetEntry(id).Category)
	uassert.Equal(t, "new description", GetEntry(id).Description)
}

func TestLeaderboardSmoothing(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	one := RegisterRealm(cross(cur), "One Vote Wonder", "gno.land/r/alice/one", CategoryGame, "")
	many := RegisterRealm(cross(cur), "Crowd Favorite", "gno.land/r/alice/many", CategoryGame, "")

	testing.SetRealm(testing.NewUserRealm(bob))
	Rate(cross(cur), one, 5, "")
	Rate(cross(cur), many, 5, "")

	testing.SetRealm(testing.NewUserRealm(carol))
	Rate(cross(cur), many, 4, "")

	testing.SetRealm(testing.NewUserRealm(dave))
	Rate(cross(cur), many, 5, "")

	// one: (500+900)/4 = 350. many: (1400+900)/6 = 383. Crowd wins.
	uassert.Equal(t, 350, SmoothedScoreX100(one))
	uassert.Equal(t, 383, SmoothedScoreX100(many))

	board := Leaderboard("", 0)
	uassert.Equal(t, many, board[0])
	uassert.Equal(t, one, board[1])

	games := Leaderboard(CategoryGame, 1)
	uassert.Equal(t, 1, len(games))
	uassert.Equal(t, many, games[0])

	uassert.Equal(t, 0, len(Leaderboard(CategoryDeFi, 0)))

	recent := RecentEntries(1)
	uassert.Equal(t, many, recent[0])
}

func TestRenderPages(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := RegisterRealm(cross(cur), "Realm [One]", "gno.land/r/alice/one", CategoryGame, "A | tricky | description")

	testing.SetRealm(testing.NewUserRealm(bob))
	Rate(cross(cur), id, 5, "great [link](http://evil.example)")

	home := Render("")
	if !strings.Contains(home, "Tavern Guide") {
		t.Fatal("home missing title")
	}
	if !strings.Contains(home, "Realm (One)") {
		t.Fatal("home should render sanitized name")
	}

	entry := Render("e/1")
	if !strings.Contains(entry, "great (link)(http://evil.example)") {
		t.Fatal("entry page should render sanitized review")
	}
	if strings.Contains(entry, "[link]") {
		t.Fatal("review markdown link was not sanitized")
	}

	missing := Render("e/42")
	if !strings.Contains(missing, "Entry not found") {
		t.Fatal("missing entry page wrong")
	}

	cat := Render("c/game")
	if !strings.Contains(cat, "Realm (One)") {
		t.Fatal("category page missing entry")
	}
	badCat := Render("c/music")
	if !strings.Contains(badCat, "Unknown category") {
		t.Fatal("bad category page wrong")
	}
}
