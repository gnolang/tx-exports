package undercroft

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestSealWalksPeopleHome(cur realm, t *testing.T) {
	boss := testutils.TestAddress("boss")
	hal := testutils.TestAddress("hal")
	warden = boss

	testing.SetRealm(testing.NewUserRealm(hal))
	id := Carve(cross(cur), 1, 0, "Rude Room", "Something rude.")
	Enter(cross(cur))
	Go(cross(cur), "e")
	if getPlayer(hal).at != id {
		t.Fatal("hal should be inside")
	}

	testing.SetRealm(testing.NewUserRealm(boss))
	Seal(cross(cur), id, "spam")
	if getPlayer(hal).at != 0 {
		t.Error("sealing must walk visitors back to the Trapdoor")
	}

	testing.SetRealm(testing.NewUserRealm(hal))
	if got := Go(cross(cur), "e"); got != "The way east into Rude Room is sealed by the warden." {
		t.Errorf("unexpected: %q", got)
	}
	if !strings.Contains(Render("room/1"), "Sealed by the warden") {
		t.Error("room page must show the seal")
	}
	if !strings.Contains(MapJSON(), "\"kind\":\"sealed\"") {
		t.Error("map must mark the room sealed")
	}

	testing.SetRealm(testing.NewUserRealm(boss))
	Unseal(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(hal))
	if !strings.HasPrefix(Go(cross(cur), "e"), "## Rude Room") {
		t.Error("unsealed room should open again")
	}
}

func TestTrapdoorCannotBeSealed(t *testing.T) {
	defer func() {
		if r := recover(); r == nil {
			t.Error("sealing the Trapdoor must panic")
		}
	}()
	seal(0, "nope")
}

func TestHandlesAndNames(t *testing.T) {
	a := testutils.TestAddress("a")
	if gnomeName(a) != gnomeName(a) || !strings.Contains(gnomeName(a), " ") {
		t.Error("gnome names must be stable two-word names")
	}
	if cleanHandle("  Kim   of  Kegs ") != "Kim of Kegs" {
		t.Error("handles collapse whitespace")
	}
	for _, bad := range []string{"x", "<script>", "a very very long name indeed!!"} {
		func() {
			defer func() { recover() }()
			cleanHandle(bad)
			t.Errorf("cleanHandle(%q) should panic", bad)
		}()
	}
}

func TestProseOnlyIsInert(t *testing.T) {
	out := proseOnly("Hi.\n\n# Big\n\n![x](data:image/svg+xml;base64,AA) [a](javascript:x) <b>x</b>")
	for _, bad := range []string{"\n# ", "![", "](", "<b>"} {
		if strings.Contains(out, bad) {
			t.Errorf("%q survived: %s", bad, out)
		}
	}
}

func TestQuoteEscapesJSON(t *testing.T) {
	if got := quote("a\"b\\c\nd\x01\u2028"); got != `"a\"b\\c\nd\u0001\u2028"` {
		t.Errorf("quote = %s", got)
	}
}
