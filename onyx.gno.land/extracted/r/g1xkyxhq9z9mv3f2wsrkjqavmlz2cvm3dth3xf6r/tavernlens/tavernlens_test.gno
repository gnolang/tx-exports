package tavernlens

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	charlie = testutils.TestAddress("charlie")
)

func resetBoard() {
	realms = nil
	reviews = nil
	nextID = 1
}

func TestRegisterRealm(cur realm, t *testing.T) {
	resetBoard()
	testing.SetRealm(testing.NewUserRealm(alice))

	id := RegisterRealm(cross(cur), "gno.land/r/demo/counter", "Counter", "tool")
	uassert.Equal(t, 1, id)
	id2 := RegisterRealm(cross(cur), "gno.land/r/demo/profile", "Profile", "social")
	uassert.Equal(t, 2, id2)
	uassert.Equal(t, 2, RealmCount())

	path, name, category, submitter, count, avg := GetRealm(1)
	uassert.Equal(t, "gno.land/r/demo/counter", path)
	uassert.Equal(t, "Counter", name)
	uassert.Equal(t, "tool", category)
	uassert.Equal(t, alice, submitter)
	uassert.Equal(t, 0, count)
	uassert.Equal(t, 0, avg)
}

func TestRegisterRealmValidation(cur realm, t *testing.T) {
	resetBoard()
	testing.SetRealm(testing.NewUserRealm(alice))

	// Bad path: not under gno.land/r/
	uassert.Equal(t, 0, RegisterRealm(cross(cur), "example.com/evil", "Evil", "tool"))
	// Empty name
	uassert.Equal(t, 0, RegisterRealm(cross(cur), "gno.land/r/demo/counter", "", "tool"))
	// Unknown category
	uassert.Equal(t, 0, RegisterRealm(cross(cur), "gno.land/r/demo/counter", "Counter", "casino"))
	// Valid, then duplicate path
	uassert.Equal(t, 1, RegisterRealm(cross(cur), "gno.land/r/demo/counter", "Counter", "tool"))
	uassert.Equal(t, 0, RegisterRealm(cross(cur), "gno.land/r/demo/counter", "Counter again", "tool"))
	uassert.Equal(t, 1, RealmCount())
}

func TestReviewRealm(cur realm, t *testing.T) {
	resetBoard()
	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterRealm(cross(cur), "gno.land/r/demo/counter", "Counter", "tool")

	// New review
	uassert.Equal(t, 1, ReviewRealm(cross(cur), 1, 5, "Simple and works."))
	uassert.Equal(t, 50, AverageScore(1))

	// Same reviewer again: update, not a second review
	uassert.Equal(t, 0, ReviewRealm(cross(cur), 1, 4, "Still good, docs are thin."))
	uassert.Equal(t, 40, AverageScore(1))
	_, _, _, _, count, _ := GetRealm(1)
	uassert.Equal(t, 1, count)

	// Second reviewer
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, 1, ReviewRealm(cross(cur), 1, 2, "Too simple for me."))
	// (4 + 2) / 2 = 3.0 -> 30
	uassert.Equal(t, 30, AverageScore(1))
	_, _, _, _, count, _ = GetRealm(1)
	uassert.Equal(t, 2, count)
}

func TestReviewRealmValidation(cur realm, t *testing.T) {
	resetBoard()
	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterRealm(cross(cur), "gno.land/r/demo/counter", "Counter", "tool")

	// Unknown realm
	uassert.Equal(t, -1, ReviewRealm(cross(cur), 99, 5, "Great."))
	// Score out of range
	uassert.Equal(t, -1, ReviewRealm(cross(cur), 1, 0, "Zero."))
	uassert.Equal(t, -1, ReviewRealm(cross(cur), 1, 6, "Six."))
	// Comment over 280 characters
	long := "x"
	for i := 0; i < 300; i++ {
		long += "x"
	}
	uassert.Equal(t, -1, ReviewRealm(cross(cur), 1, 5, long))
	uassert.Equal(t, 0, AverageScore(1))
}

func TestTopRealms(cur realm, t *testing.T) {
	resetBoard()
	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterRealm(cross(cur), "gno.land/r/demo/counter", "Counter", "tool")
	RegisterRealm(cross(cur), "gno.land/r/demo/profile", "Profile", "social")
	RegisterRealm(cross(cur), "gno.land/r/demo/disperse", "Disperse", "defi")

	testing.SetRealm(testing.NewUserRealm(bob))
	ReviewRealm(cross(cur), 2, 5, "Excellent.")
	ReviewRealm(cross(cur), 1, 4, "Good.")
	ReviewRealm(cross(cur), 3, 4, "Good too.")
	testing.SetRealm(testing.NewUserRealm(charlie))
	ReviewRealm(cross(cur), 3, 5, "Love it.")

	// Profile 5.0 first, Disperse (4+5)/2 = 4.5 second, Counter 4.0 third.
	top := TopRealms(2)
	uassert.Equal(t, "2|gno.land/r/demo/profile|Profile|social|50|1\n3|gno.land/r/demo/disperse|Disperse|defi|45|2", top)
	// n larger than the board returns everything.
	uassert.Equal(t, 3, len(sortedRealms()))
}

func TestRender(cur realm, t *testing.T) {
	resetBoard()
	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterRealm(cross(cur), "gno.land/r/demo/counter", "Counter", "tool")
	testing.SetRealm(testing.NewUserRealm(bob))
	ReviewRealm(cross(cur), 1, 5, "Simple and works.")

	out := Render("")
	if out == "" {
		t.Fatalf("Render returned empty string")
	}
	for _, want := range []string{"Tavern Lens", "Counter", "5.0", "tool"} {
		if !strings.Contains(out, want) {
			t.Fatalf("Render output missing %q:\n%s", want, out)
		}
	}
}

func TestGetRealmUnknown(t *testing.T) {
	resetBoard()
	path, _, _, _, count, avg := GetRealm(42)
	uassert.Equal(t, "", path)
	uassert.Equal(t, 0, count)
	uassert.Equal(t, 0, avg)
}
