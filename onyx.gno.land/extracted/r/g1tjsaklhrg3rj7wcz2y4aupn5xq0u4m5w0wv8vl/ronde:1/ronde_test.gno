package ronde

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

var (
	alice = address("g1alice000000000000000000000000000000000")
	bob   = address("g1bob00000000000000000000000000000000000")
	citra = address("g1citra000000000000000000000000000000000")
	dodi  = address("g1dodi0000000000000000000000000000000000")
)

func reset() {
	circles = nil
	reps = make(map[address]Reputation)
	totalPots = 0
	pkg := chain.PackageAddress("gno.land/r/g1tjsaklhrg3rj7wcz2y4aupn5xq0u4m5w0wv8vl/ronde")
	testing.IssueCoins(pkg, chain.Coins{{"ugnot", 100000000000}})
}

// Each helper sets the realm and crosses in the same frame:
// testing.SetRealm is frame-scoped.
func createAs(cur realm, who address, name string, contribution int64, maxMembers int, roundMinutes int64) int {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	return CreateCircle(cross(cur), name, contribution, maxMembers, roundMinutes)
}
func joinAs(cur realm, who address, id int) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	Join(cross(cur), id)
}
func startAs(cur realm, who address, id int) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	Start(cross(cur), id)
}
func cancelAs(cur realm, who address, id int) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	Cancel(cross(cur), id)
}
func closeAs(cur realm, who address, id int) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
	CloseRound(cross(cur), id)
}

func payAs(cur realm, who address, id int, amount int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(chain.Coins{{"ugnot", amount}})
	Pay(cross(cur), id)
}

func mustPanic(cur realm, t *testing.T, substr string, f func()) {
	t.Helper()
	uassert.AbortsWithMessage(t, cur, substr, f)
}

// setupCircle returns a started 3-member circle, contribution 100.
func setupCircle(cur realm) int {
	id := createAs(cur, alice, "Arisan RT 05", 100, 10, 60)
	joinAs(cur, bob, id)
	joinAs(cur, citra, id)
	startAs(cur, alice, id)
	return id
}

func TestFullCircleEveryoneWinsOnce(cur realm, t *testing.T) {
	reset()
	id := setupCircle(cur)
	members := []address{alice, bob, citra}
	for round := 1; round <= 3; round++ {
		for _, m := range members {
			payAs(cur, m, id, 100)
		}
	}
	c := circles[id-1]
	if c.Status != StatusDone {
		t.Fatalf("status = %v, want done", c.Status)
	}
	if len(c.Results) != 3 {
		t.Fatalf("results = %d, want 3", len(c.Results))
	}
	winners := make(map[address]bool)
	for _, r := range c.Results {
		if r.Pot != 300 {
			t.Fatalf("pot = %d, want 300", r.Pot)
		}
		if winners[r.Winner] {
			t.Fatalf("winner %s won twice", r.Winner)
		}
		winners[r.Winner] = true
	}
	if len(winners) != 3 {
		t.Fatalf("distinct winners = %d, want 3", len(winners))
	}
	if totalPots != 900 {
		t.Fatalf("totalPots = %d, want 900", totalPots)
	}
	for _, m := range members {
		rep := GetReputation(m)
		if rep.RoundsPaid != 3 || rep.RoundsMissed != 0 || rep.PotsWon != 1 || rep.TotalWon != 300 || rep.TotalPaid != 300 {
			t.Fatalf("rep %s = %+v", m, rep)
		}
	}
}

func TestCloseRoundAfterDeadlineStrikesNonPayer(cur realm, t *testing.T) {
	reset()
	id := setupCircle(cur)
	payAs(cur, alice, id, 100)
	payAs(cur, bob, id, 100)
	// citra does not pay; deadline not yet passed
	mustPanic(cur, t, "round deadline has not passed", func() { closeAs(cur, dodi, id) })
	circles[id-1].Deadline = 1 // force past
	closeAs(cur, dodi, id)
	c := circles[id-1]
	if len(c.Results) != 1 || c.Results[0].Pot != 200 || c.Results[0].Paid != 2 {
		t.Fatalf("result = %+v", c.Results)
	}
	if GetReputation(citra).RoundsMissed != 1 {
		t.Fatalf("citra strikes = %d, want 1", GetReputation(citra).RoundsMissed)
	}
	if c.Round != 2 || c.Status != StatusActive {
		t.Fatalf("round/status = %d/%v", c.Round, c.Status)
	}
}

func TestPayGuards(cur realm, t *testing.T) {
	reset()
	id := setupCircle(cur)
	// non-member
	mustPanic(cur, t, "not a member of this circle", func() { payAs(cur, dodi, id, 100) })
	// wrong amount
	mustPanic(cur, t, "must pay exactly the contribution", func() { payAs(cur, alice, id, 99) })
	mustPanic(cur, t, "must pay exactly the contribution", func() { payAs(cur, alice, id, 101) })
	// double pay
	payAs(cur, alice, id, 100)
	mustPanic(cur, t, "already paid this round", func() { payAs(cur, alice, id, 100) })
	// no such circle
	mustPanic(cur, t, "no such circle", func() { payAs(cur, bob, 99, 100) })
}

func TestCreateJoinStartGuards(cur realm, t *testing.T) {
	reset()
	mustPanic(cur, t, "name must not be empty", func() { createAs(cur, alice, "  ", 100, 10, 60) })
	mustPanic(cur, t, "contribution out of range", func() { createAs(cur, alice, "x", 0, 10, 60) })
	mustPanic(cur, t, "maxMembers out of range (3-50)", func() { createAs(cur, alice, "x", 100, 2, 60) })
	mustPanic(cur, t, "maxMembers out of range (3-50)", func() { createAs(cur, alice, "x", 100, 51, 60) })
	mustPanic(cur, t, "roundMinutes out of range (1-525600)", func() { createAs(cur, alice, "x", 100, 10, 0) })
	id := createAs(cur, alice, "Kecil", 100, 3, 60)
	mustPanic(cur, t, "need at least 3 members to start", func() { startAs(cur, alice, id) })
	mustPanic(cur, t, "already a member", func() { joinAs(cur, alice, id) })
	joinAs(cur, bob, id)
	mustPanic(cur, t, "only the organiser can start", func() { startAs(cur, bob, id) })
	joinAs(cur, citra, id)
	mustPanic(cur, t, "circle is full", func() { joinAs(cur, dodi, id) })
	startAs(cur, alice, id)
	mustPanic(cur, t, "circle is not open for joining", func() { joinAs(cur, dodi, id) })
	mustPanic(cur, t, "only an open circle can be cancelled", func() { cancelAs(cur, alice, id) })
}

func TestCancelOpenCircle(cur realm, t *testing.T) {
	reset()
	id := createAs(cur, alice, "Batal", 100, 10, 60)
	mustPanic(cur, t, "only the organiser can cancel", func() { cancelAs(cur, bob, id) })
	cancelAs(cur, alice, id)
	if circles[id-1].Status != StatusCancelled {
		t.Fatalf("status = %v", circles[id-1].Status)
	}
}

func TestRenderPages(cur realm, t *testing.T) {
	reset()
	home := Render("")
	if !strings.Contains(home, "No circles yet") {
		t.Fatalf("empty home missing placeholder")
	}
	id := setupCircle(cur)
	payAs(cur, alice, id, 100)
	home = Render("")
	if !strings.Contains(home, "Arisan RT 05") || !strings.Contains(home, "active") {
		t.Fatalf("home missing circle:\n%s", home)
	}
	page := Render("circle/1")
	if !strings.Contains(page, "Paid this round: 1/3") {
		t.Fatalf("circle page wrong:\n%s", page)
	}
	member := Render("member/" + string(alice))
	if !strings.Contains(member, "Rounds paid: **1**") {
		t.Fatalf("member page wrong:\n%s", member)
	}
	if !strings.Contains(Render("help"), "The draw") {
		t.Fatalf("help missing draw section")
	}
	if !strings.Contains(Render("circle/99"), "No such circle") {
		t.Fatalf("bad circle path not handled")
	}
}

func TestNameSanitized(cur realm, t *testing.T) {
	reset()
	id := createAs(cur, alice, "a|b`c<d>\n", 100, 10, 60)
	name := circles[id-1].Name
	if strings.ContainsAny(name, "|`<>") {
		t.Fatalf("name not sanitized: %q", name)
	}
}
