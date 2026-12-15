package promiseledger

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/urequire/v0"
)

func TestCreateAndCheckIn(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreatePromise(cross(cur), "ship every day", 30)
	if id < 1 {
		t.Fatalf("expected positive id, got %d", id)
	}
	CheckIn(cross(cur), id, "https://example.com/day1")
	if StreakOf(id) != 1 {
		t.Fatalf("expected streak 1, got %d", StreakOf(id))
	}
	out := Render("")
	if !strings.Contains(out, "ship every day") || !strings.Contains(out, alice.String()) {
		t.Fatalf("render missing title/owner: %s", out)
	}
	detail := Render(strconv.Itoa(id))
	if !strings.Contains(detail, "https://example.com/day1") {
		t.Fatalf("detail missing proof: %s", detail)
	}
}

func TestOnlyOwnerChecksIn(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	id := CreatePromise(cross(cur), "bob promise", 7)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("mallory")))
	urequire.AbortsContains(t, cur, "only owner", func() {
		CheckIn(cross(cur), id, "https://example.com/fake")
	})
}

func TestProofMustBeHTTPS(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("carol")))
	id := CreatePromise(cross(cur), "carol promise", 7)
	urequire.AbortsContains(t, cur, "https://", func() {
		CheckIn(cross(cur), id, "http://example.com/day1")
	})
}

func TestDoubleCheckInSameDayAborts(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("dave")))
	id := CreatePromise(cross(cur), "dave promise", 7)
	CheckIn(cross(cur), id, "https://example.com/day1")
	urequire.AbortsContains(t, cur, "already checked in", func() {
		CheckIn(cross(cur), id, "https://example.com/day1-again")
	})
}

func TestInvalidDaysAborts(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("erin")))
	urequire.AbortsContains(t, cur, "days must be", func() {
		CreatePromise(cross(cur), "bad", 0)
	})
}
