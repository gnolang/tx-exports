package ring

import (
	"strconv"
	"strings"
	"testing"
)

const (
	pathA = "gno.land/r/test/a"
	pathB = "gno.land/r/test/b"
	pathC = "gno.land/r/test/c"

	alice     = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	alicePath = "gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/"
)

func reset() {
	members = nil
	removed = map[string]bool{}
}

func joinAs(cur realm, path, title string) {
	testing.SetRealm(testing.NewCodeRealm(path))
	Join(cross(cur), title)
}

func addAs(cur realm, who address, path, title string) {
	testing.SetRealm(testing.NewUserRealm(who))
	Add(cross(cur), path, title)
}

func removeAs(cur realm, who address, path string) {
	testing.SetRealm(testing.NewUserRealm(who))
	Remove(cross(cur), path)
}

func TestJoinAndNeighbours(cur realm, t *testing.T) {
	reset()
	joinAs(cur, pathA, "Alpha")
	joinAs(cur, pathB, "Beta")
	joinAs(cur, pathC, "Gamma")

	got := Footer(pathA)
	if !strings.Contains(got, "previous: [Gamma](/r/test/c)") || !strings.Contains(got, "next: [Beta](/r/test/b)") {
		t.Fatalf("wrong neighbours: %s", got)
	}
}

func TestJoinTwiceUpdatesTitle(cur realm, t *testing.T) {
	reset()
	joinAs(cur, pathA, "Alpha")
	joinAs(cur, pathA, "Alpha Two")

	if Size() != 1 || !strings.Contains(Render(""), "Alpha Two") {
		t.Fatal("title was not updated")
	}
}

func TestLeave(cur realm, t *testing.T) {
	reset()
	joinAs(cur, pathA, "Alpha")
	testing.SetRealm(testing.NewCodeRealm(pathA))
	Leave(cross(cur))

	if Has(pathA) || Footer(pathA) != "" {
		t.Fatal("member was not removed")
	}
}

func TestUserCannotJoin(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))

	if revive(func() { Join(cross(cur), "Not a realm") }) == nil || Size() != 0 {
		t.Fatal("a user account must not be able to join")
	}
}

func TestBadTitlesRejected(cur realm, t *testing.T) {
	reset()
	for _, title := range []string{"   ", strings.Repeat("x", maxTitle+1), "a\tb", "a\nb"} {
		testing.SetRealm(testing.NewCodeRealm(pathA))
		if revive(func() { Join(cross(cur), title) }) == nil || Size() != 0 {
			t.Fatalf("title %q must be rejected", title)
		}
	}
}

func TestOwnerCanListAndDrop(cur realm, t *testing.T) {
	reset()
	addAs(cur, alice, alicePath+"app", "App")

	if !Has(alicePath+"app") || !strings.Contains(Render(""), "(listed by owner)") {
		t.Fatal("realm was not listed")
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	Drop(cross(cur), alicePath+"app")
	if Size() != 0 {
		t.Fatal("realm was not dropped")
	}
}

func TestCannotListOthersOrBadPaths(cur realm, t *testing.T) {
	reset()
	bad := []string{pathA, alicePath, alicePath + "a//b", alicePath + "a)(x", alicePath + "A",
		alicePath + strings.Repeat("a", maxPath)}
	for _, path := range bad {
		testing.SetRealm(testing.NewUserRealm(alice))
		if revive(func() { Add(cross(cur), path, "App") }) == nil || Size() != 0 {
			t.Fatalf("path %q must be rejected", path)
		}
	}
}

func TestRealmCannotUseAdd(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm(pathA))

	if revive(func() { Add(cross(cur), alicePath+"app", "App") }) == nil || Size() != 0 {
		t.Fatal("only a user account may call Add")
	}
}

func TestListingLimitPerAddress(cur realm, t *testing.T) {
	reset()
	for i := 0; i < maxListedPerOwner; i++ {
		addAs(cur, alice, alicePath+"app"+strconv.Itoa(i), "App")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if revive(func() { Add(cross(cur), alicePath+"more", "More") }) == nil {
		t.Fatal("listing limit not enforced")
	}
	// Renaming an existing listing is still allowed at the limit.
	addAs(cur, alice, alicePath+"app0", "Renamed")
	if Size() != maxListedPerOwner || !strings.Contains(Render(""), "Renamed") {
		t.Fatal("rename failed")
	}
}

func TestCodeJoinWinsOverListing(cur realm, t *testing.T) {
	reset()
	path := alicePath + "app"
	addAs(cur, alice, path, "Listed")
	joinAs(cur, path, "Joined")

	if strings.Contains(Render(""), "(listed by owner)") {
		t.Fatal("joining by code should replace the listing")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if revive(func() { Add(cross(cur), path, "Again") }) == nil {
		t.Fatal("Add must not override a realm that joined by code")
	}
}

func TestAdminRemoveAndRestore(cur realm, t *testing.T) {
	reset()
	joinAs(cur, pathA, "Spam")
	removeAs(cur, admin, pathA)
	if Has(pathA) {
		t.Fatal("not removed")
	}

	testing.SetRealm(testing.NewCodeRealm(pathA))
	if revive(func() { Join(cross(cur), "Spam again") }) == nil {
		t.Fatal("a removed realm must not rejoin")
	}

	testing.SetRealm(testing.NewUserRealm(admin))
	Restore(cross(cur), pathA)
	joinAs(cur, pathA, "Reformed")
	if !Has(pathA) {
		t.Fatal("restore did not work")
	}
}

func TestOnlyAdminCanRemove(cur realm, t *testing.T) {
	reset()
	joinAs(cur, pathA, "Alpha")

	testing.SetRealm(testing.NewUserRealm(alice))
	if revive(func() { Remove(cross(cur), pathA) }) == nil || !Has(pathA) {
		t.Fatal("a stranger removed a member")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if revive(func() { Restore(cross(cur), pathA) }) == nil {
		t.Fatal("a stranger called Restore")
	}
}

func fill(n int) {
	reset()
	for i := 0; i < n; i++ {
		s := strconv.Itoa(i)
		members = append(members, member{path: "gno.land/r/test/m" + s, title: "M" + s})
	}
}

func TestListAndPages(t *testing.T) {
	fill(pageSize + 2)

	got := List(1, 2)
	want := "gno.land/r/test/m1\tM1\tcode\ngno.land/r/test/m2\tM2\tcode\n"
	if got != want {
		t.Fatalf("List = %q", got)
	}
	if List(1000, 10) != "" || strings.Count(List(-5, 1000), "\n") != pageSize {
		t.Fatal("List bounds are wrong")
	}
	if !strings.Contains(Render(""), "[Next page]") || !strings.Contains(Render("2"), "M51") {
		t.Fatal("pages are wrong")
	}
	if strings.Contains(Render("2"), "[Next page]") {
		t.Fatal("last page must not link onwards")
	}
}

func TestFullLoopRejectsNewMembers(cur realm, t *testing.T) {
	fill(maxMembers)
	testing.SetRealm(testing.NewCodeRealm(pathA))

	if revive(func() { Join(cross(cur), "One too many") }) == nil || Size() != maxMembers {
		t.Fatal("the cap was not enforced")
	}
}
