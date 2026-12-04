package guestbook

import (
	"strings"
	"testing"
)

const alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")

func reset() {
	entries = nil
	nextID = 1
	keepTotal = 100
	keepEach = 5
}

func signAs(cur realm, who address, message string) {
	testing.SetRealm(testing.NewUserRealm(who))
	Sign(cross(cur), message)
}

func joined() bool {
	return strings.Contains(Render(""), "**PulseLoop**")
}

func TestJoinedOnDeploy(t *testing.T) {
	if !joined() {
		t.Fatal("init did not join the loop")
	}
}

func TestSignAddsALine(cur realm, t *testing.T) {
	reset()
	signAs(cur, alice, "hello loop")

	if Count() != 1 {
		t.Fatal("expected one line, got ", Count())
	}
	if !strings.Contains(Render(""), "hello loop") {
		t.Fatal("the line is not shown")
	}
}

func TestSignNeedsAUserCall(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/other"))

	r := revive(func() {
		Sign(cross(cur), "from a realm")
	})
	if r == nil || Count() != 0 {
		t.Fatal("a realm must not be able to sign")
	}
}

func TestBadMessagesAreRejected(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))

	for _, bad := range []string{"", "   ", strings.Repeat("x", maxMessage+1), "two\nlines"} {
		r := revive(func() {
			Sign(cross(cur), bad)
		})
		if r == nil {
			t.Fatal("this message must be rejected: ", bad)
		}
	}
	if Count() != 0 {
		t.Fatal("no bad message may be stored")
	}
}

func TestEachAddressKeepsItsLatestLines(cur realm, t *testing.T) {
	reset()
	for _, m := range []string{"line 1", "line 2", "line 3", "line 4", "line 5", "line 6", "line 7"} {
		signAs(cur, alice, m)
	}

	if Count() != keepEach {
		t.Fatal("expected ", keepEach, " lines, got ", Count())
	}
	page := Render("")
	if strings.Contains(page, "line 1") || strings.Contains(page, "line 2") {
		t.Fatal("the oldest lines should be gone")
	}
	if !strings.Contains(page, "line 7") {
		t.Fatal("the latest line should be shown")
	}
}

func TestTheBookKeepsTheLatestLines(cur realm, t *testing.T) {
	reset()
	keepTotal = 3
	signAs(cur, alice, "a1")
	signAs(cur, owner, "b1")
	signAs(cur, alice, "a2")
	signAs(cur, owner, "b2")

	if Count() != 3 {
		t.Fatal("expected 3 lines, got ", Count())
	}
	if strings.Contains(Render(""), "a1") {
		t.Fatal("the oldest line should be gone")
	}
}

func TestMarkupIsNotRendered(cur realm, t *testing.T) {
	reset()
	signAs(cur, alice, "[click](javascript:alert(1))")

	if strings.Contains(Render(""), "[click](javascript") {
		t.Fatal("markup in a line must not be rendered as a link")
	}
}

func TestOwnerCanDelete(cur realm, t *testing.T) {
	reset()
	signAs(cur, alice, "spam")

	testing.SetRealm(testing.NewUserRealm(owner))
	Delete(cross(cur), 1)

	if Count() != 0 {
		t.Fatal("the line should be deleted")
	}
}

func TestStrangerCannotDelete(cur realm, t *testing.T) {
	reset()
	signAs(cur, alice, "mine")

	testing.SetRealm(testing.NewUserRealm(alice))
	r := revive(func() {
		Delete(cross(cur), 1)
	})
	if r == nil || Count() != 1 {
		t.Fatal("only the owner may delete")
	}
}

func TestStrangerCannotLeave(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))

	r := revive(func() {
		LeaveLoop(cross(cur))
	})
	if r == nil || !joined() {
		t.Fatal("only the owner may leave")
	}
}

func TestOwnerCanLeaveAndRejoin(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	LeaveLoop(cross(cur))

	if joined() {
		t.Fatal("realm is still in the loop")
	}

	JoinLoop(cross(cur))
	if !joined() {
		t.Fatal("realm did not rejoin the loop")
	}
}
