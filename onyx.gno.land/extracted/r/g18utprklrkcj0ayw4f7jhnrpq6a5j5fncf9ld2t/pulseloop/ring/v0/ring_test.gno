package ring

import (
	"strings"
	"testing"
)

const (
	pathA = "gno.land/r/test/a"
	pathB = "gno.land/r/test/b"
	pathC = "gno.land/r/test/c"
)

func joinAs(cur realm, path, title string) {
	testing.SetRealm(testing.NewCodeRealm(path))
	Join(cross(cur), title)
}

func TestJoinAndNeighbours(cur realm, t *testing.T) {
	members = nil
	joinAs(cur, pathA, "Alpha")
	joinAs(cur, pathB, "Beta")
	joinAs(cur, pathC, "Gamma")

	if Size() != 3 {
		t.Fatalf("size = %d, want 3", Size())
	}
	got := Footer(pathA)
	if !strings.Contains(got, "previous: [Gamma](/r/test/c)") {
		t.Fatalf("wrong previous neighbour: %s", got)
	}
	if !strings.Contains(got, "next: [Beta](/r/test/b)") {
		t.Fatalf("wrong next neighbour: %s", got)
	}
}

func TestJoinTwiceUpdatesTitle(cur realm, t *testing.T) {
	members = nil
	joinAs(cur, pathA, "Alpha")
	joinAs(cur, pathA, "Alpha Two")

	if Size() != 1 {
		t.Fatalf("size = %d, want 1", Size())
	}
	if !strings.Contains(Render(""), "Alpha Two") {
		t.Fatal("title was not updated")
	}
}

func TestLeave(cur realm, t *testing.T) {
	members = nil
	joinAs(cur, pathA, "Alpha")
	joinAs(cur, pathB, "Beta")

	testing.SetRealm(testing.NewCodeRealm(pathA))
	Leave(cross(cur))

	if Size() != 1 || Footer(pathA) != "" {
		t.Fatal("member was not removed")
	}
}

func TestUserCannotJoin(cur realm, t *testing.T) {
	members = nil
	testing.SetRealm(testing.NewUserRealm(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")))

	r := revive(func() {
		Join(cross(cur), "Not a realm")
	})
	if r == nil || Size() != 0 {
		t.Fatal("a user account must not be able to join")
	}
}

func TestEmptyTitleRejected(cur realm, t *testing.T) {
	members = nil
	testing.SetRealm(testing.NewCodeRealm(pathA))

	r := revive(func() {
		Join(cross(cur), "   ")
	})
	if r == nil || Size() != 0 {
		t.Fatal("empty title must be rejected")
	}
}
