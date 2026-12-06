package bureau404

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// records_test.gno: the Hall of Records, ranks and badges (DESIGN_V2 3.2).

func TestHallOfRecordsBounded(t *testing.T) {
	resetState()
	holder := func(i int) address { return testutils.TestAddress("holder" + itoa(i)) }
	for i := 0; i < HallSize+1; i++ {
		updateHall(holder(i), 1, int64(100+i))
	}
	rows := hallRows(HallSize + 5)
	if len(hall) != HallSize || len(rows) != HallSize {
		t.Fatalf("hall must keep %d rows, has %d", HallSize, len(hall))
	}
	for i, r := range rows {
		if r.Address != holder(i) || r.Height != int64(100+i) || r.Held != 1 {
			t.Fatalf("row %d: %v", i, r)
		}
	}
	// A second permit moves a holder to the top, without a duplicate row.
	updateHall(holder(5), 2, 900)
	rows = hallRows(HallSize)
	if len(rows) != HallSize || rows[0].Address != holder(5) || rows[0].Held != 2 || rows[1].Address != holder(0) {
		t.Fatalf("promotion: %v", hall)
	}
	seen := 0
	for _, r := range rows {
		if r.Address == holder(5) {
			seen++
		}
	}
	if seen != 1 {
		t.Fatalf("holder5 appears %d times", seen)
	}
	// More permits rank first; the last row drops out.
	updateHall(holder(99), 3, 1000)
	rows = hallRows(HallSize)
	if rows[0].Address != holder(99) || rows[1].Address != holder(5) || rows[HallSize-1].Address != holder(18) {
		t.Fatalf("order: %v", hall)
	}
	// Equal permits: the earlier height ranks first, so a latecomer with one
	// permit does not enter a full hall.
	updateHall(holder(50), 1, 5000)
	for _, r := range hallRows(HallSize) {
		if r.Address == holder(50) {
			t.Fatalf("a later holder with as many permits must not displace an earlier one")
		}
	}
	updateHall(holder(51), 2, 950)
	rows = hallRows(3)
	if len(rows) != 3 || rows[1].Address != holder(5) || rows[2].Address != holder(51) {
		t.Fatalf("tie on permits held: %v", rows)
	}
}

func TestTitles(t *testing.T) {
	want := []string{
		"Applicant",
		"Licensed Citizen",
		"Certified Nuisance",
		"Senior Loophole Officer",
		"Undersecretary of Technicalities",
		"Deputy Minister of Exceptions",
		"Minister Without Portfolio",
	}
	for n, w := range want {
		expectEq(t, "title "+itoa(n), w, titleFor(n))
	}
	expectEq(t, "clamp high", want[NumPermits], titleFor(NumPermits+1))
	expectEq(t, "clamp low", want[0], titleFor(-1))
}

func TestCleanAppealAndBadges(cur realm, t *testing.T) {
	freshBureau(julyTime)
	// Alice: grass on the first appeal.
	approve(cur, t, alice, bob, "grass")
	if !getApplication(permitGrass, alice).CleanAppeal {
		t.Fatalf("first-appeal approval must be clean")
	}
	if b := citizenBadges(alice); len(b) != 1 || b[0] != "Clean Record" {
		t.Fatalf("badges: %v", b)
	}
	// Opinion on the second appeal: no longer a Clean Record.
	testing.SetRealm(testing.NewUserRealm(bob))
	Apply(cross(cur), "opinion")
	OfferPoolWitness(cross(cur), "opinion", 3)
	testing.SetRealm(testing.NewUserRealm(alice))
	Apply(cross(cur), "opinion")
	f, d := answers(alice, "opinion")
	Appeal(cross(cur), "opinion", "WRONG", d, PoolWitness)
	expectPrefix(t, "opinion", "APPROVED:B404-V2-OPINION-1", Appeal(cross(cur), "opinion", f, d, PoolWitness))
	if getApplication(permitOpinion, alice).CleanAppeal {
		t.Fatalf("second-appeal approval is not clean")
	}
	if b := citizenBadges(alice); len(b) != 0 {
		t.Fatalf("badges: %v", b)
	}
	// Bob: three pool offers used makes a Good Samaritan.
	for _, who := range []address{charlie, dave} {
		testing.SetRealm(testing.NewUserRealm(who))
		Apply(cross(cur), "opinion")
		fw, dw := answers(who, "opinion")
		expectPrefix(t, "pool claim", "APPROVED:", Appeal(cross(cur), "opinion", fw, dw, PoolWitness))
	}
	if b := citizenBadges(bob); len(b) != 1 || b[0] != "Good Samaritan" {
		t.Fatalf("bob badges: %v (used %d)", b, getApplication(permitOpinion, bob).PoolUsed)
	}
	if b := citizenBadges(dave); len(b) != 1 || b[0] != "Clean Record" {
		t.Fatalf("dave badges: %v", b)
	}
	if b := citizenBadges(testutils.TestAddress("nobody")); len(b) != 0 {
		t.Fatalf("a stranger has no badges: %v", b)
	}
}
