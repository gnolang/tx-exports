package pulse

import (
	"strings"
	"testing"
	"time"

	"gno.land/r/g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t/pulseloop/ring/v1"
)

const (
	alice     = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob       = address("g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t")
	alicePath = "gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/app"
)

func reset() {
	vouches = map[string][]vouch{}
	given = map[address]int{}
	checkins = map[string]checkin{}
	maxVouchesPerMember = 300
	maxVouchesGiven = 25
}

// join puts the realm at path in the ring, as that realm's own code.
func join(cur realm, path, title string) {
	testing.SetRealm(testing.NewCodeRealm(path))
	ring.Join(cross(cur), title)
}

func vouchAs(cur realm, who address, path, note string) {
	testing.SetRealm(testing.NewUserRealm(who))
	Vouch(cross(cur), path, note)
}

func TestVouchesAreCounted(cur realm, t *testing.T) {
	reset()
	path := "gno.land/r/test/p1"
	join(cur, path, "One")
	vouchAs(cur, alice, path, "nice")
	vouchAs(cur, bob, path, "")

	if VouchCount(path) != 2 {
		t.Fatal("expected 2 vouches")
	}
	if !strings.Contains(Render(""), "One](/r/test/p1): 2 vouches") {
		t.Fatalf("leaderboard is wrong: %s", Render(""))
	}
}

func TestOnlyMembersCanBeVouchedFor(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))

	if revive(func() { Vouch(cross(cur), "gno.land/r/test/nobody", "hi") }) == nil {
		t.Fatal("vouching for a non-member must fail")
	}
}

func TestCannotVouchForYourOwnRealm(cur realm, t *testing.T) {
	reset()
	join(cur, alicePath, "Mine")
	testing.SetRealm(testing.NewUserRealm(alice))

	if revive(func() { Vouch(cross(cur), alicePath, "me") }) == nil || VouchCount(alicePath) != 0 {
		t.Fatal("self vouch must fail")
	}
}

func TestVouchingAgainReplacesTheNote(cur realm, t *testing.T) {
	reset()
	path := "gno.land/r/test/p2"
	join(cur, path, "Two")
	vouchAs(cur, alice, path, "first")
	vouchAs(cur, alice, path, "second")

	list := VouchList(path, 0, 10)
	if VouchCount(path) != 1 || !strings.Contains(list, "second") || strings.Contains(list, "first") {
		t.Fatalf("note was not replaced: %s", list)
	}
	if given[alice] != 1 {
		t.Fatal("a second vouch for the same realm must not count again")
	}
}

func TestARealmCannotVouch(cur realm, t *testing.T) {
	reset()
	path := "gno.land/r/test/p3"
	join(cur, path, "Three")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/other"))

	if revive(func() { Vouch(cross(cur), path, "bot") }) == nil || VouchCount(path) != 0 {
		t.Fatal("only a user account may vouch")
	}
}

func TestUnvouch(cur realm, t *testing.T) {
	reset()
	path := "gno.land/r/test/p4"
	join(cur, path, "Four")
	vouchAs(cur, alice, path, "x")
	vouchAs(cur, bob, path, "y")

	testing.SetRealm(testing.NewUserRealm(alice))
	Unvouch(cross(cur), path)
	if VouchCount(path) != 1 || strings.Contains(VouchList(path, 0, 10), alice.String()) || given[alice] != 0 {
		t.Fatal("vouch was not taken back")
	}
	if revive(func() { Unvouch(cross(cur), path) }) == nil {
		t.Fatal("taking back a vouch twice must fail")
	}
}

func TestLimits(cur realm, t *testing.T) {
	reset()
	a, b := "gno.land/r/test/p5", "gno.land/r/test/p6"
	join(cur, a, "Five")
	join(cur, b, "Six")

	maxVouchesGiven = 1
	vouchAs(cur, alice, a, "")
	if revive(func() { vouchAs(cur, alice, b, "") }) == nil {
		t.Fatal("an address must not give more vouches than the limit")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Unvouch(cross(cur), a)
	vouchAs(cur, alice, b, "")

	maxVouchesPerMember = 1
	if revive(func() { vouchAs(cur, bob, b, "") }) == nil {
		t.Fatal("a realm must not hold more vouches than the limit")
	}
}

func TestBadNotesAreRejected(cur realm, t *testing.T) {
	reset()
	path := "gno.land/r/test/p7"
	join(cur, path, "Seven")
	testing.SetRealm(testing.NewUserRealm(alice))

	if revive(func() { Vouch(cross(cur), path, strings.Repeat("x", maxNote+1)) }) == nil {
		t.Fatal("a long note must fail")
	}
	if revive(func() { Vouch(cross(cur), path, "a\nb") }) == nil {
		t.Fatal("a note with a line break must fail")
	}
}

func TestOwnerChecksIn(cur realm, t *testing.T) {
	reset()
	join(cur, alicePath, "Mine")

	testing.SetRealm(testing.NewUserRealm(alice))
	CheckIn(cross(cur), alicePath)
	if !Alive(alicePath) || LastCheckIn(alicePath) == "" {
		t.Fatal("check-in was not recorded")
	}
	if !strings.HasSuffix(LastCheckIn(alicePath), "\t1") {
		t.Fatalf("expected one check-in: %s", LastCheckIn(alicePath))
	}
	if revive(func() { CheckIn(cross(cur), alicePath) }) == nil {
		t.Fatal("a second check-in on the same UTC day must fail")
	}
}

func TestOnlyTheOwnerChecksIn(cur realm, t *testing.T) {
	reset()
	join(cur, alicePath, "Mine")
	testing.SetRealm(testing.NewUserRealm(bob))

	if revive(func() { CheckIn(cross(cur), alicePath) }) == nil || Alive(alicePath) {
		t.Fatal("a stranger must not check in for someone else")
	}
}

func TestCheckInNeedsMembership(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))

	if revive(func() { CheckIn(cross(cur), "gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/notjoined") }) == nil {
		t.Fatal("a realm outside the loop must not check in")
	}
}

func TestRenderMember(cur realm, t *testing.T) {
	reset()
	path := "gno.land/r/test/p8"
	join(cur, path, "Eight")
	vouchAs(cur, alice, path, "worth a look")

	got := Render(path)
	if !strings.Contains(got, "1 vouch") || !strings.Contains(got, "worth a look") {
		t.Fatalf("member page is wrong: %s", got)
	}
	if !strings.Contains(Render("gno.land/r/test/unknown"), "Not in the loop") {
		t.Fatal("a non-member page must say so")
	}
}

// dayStart returns 00:00:00 UTC of the current day, as a unix time.
func dayStart() int64 {
	now := time.Now().Unix()
	return now - now%secondsPerDay
}

func TestCheckInAllowedOnANewUTCDay(cur realm, t *testing.T) {
	reset()
	join(cur, alicePath, "Mine")
	// The last check-in was one second before today began (UTC): a new day, even though far less than 20 hours may have passed.
	checkins[alicePath] = checkin{count: 1, last: dayStart() - 1}

	testing.SetRealm(testing.NewUserRealm(alice))
	CheckIn(cross(cur), alicePath)
	if !strings.HasSuffix(LastCheckIn(alicePath), "\t2") {
		t.Fatalf("expected two check-ins: %s", LastCheckIn(alicePath))
	}
}

func TestCheckInBlockedLaterOnTheSameUTCDay(cur realm, t *testing.T) {
	reset()
	join(cur, alicePath, "Mine")
	// The last check-in was at the very start of today (UTC): the same day, so it must fail.
	checkins[alicePath] = checkin{count: 1, last: dayStart()}

	testing.SetRealm(testing.NewUserRealm(alice))
	if revive(func() { CheckIn(cross(cur), alicePath) }) == nil {
		t.Fatal("a second check-in on the same UTC day must fail")
	}
	if !strings.HasSuffix(LastCheckIn(alicePath), "\t1") {
		t.Fatal("a refused check-in must not be counted")
	}
}
