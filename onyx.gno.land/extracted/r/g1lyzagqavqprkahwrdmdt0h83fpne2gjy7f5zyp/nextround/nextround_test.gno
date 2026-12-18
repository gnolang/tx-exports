package nextround

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1lyzagqavqprkahwrdmdt0h83fpne2gjy7f5zyp/fairpick"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	host  = testutils.TestAddress("host")
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

const (
	sa = "alice-secret-0001"
	sb = "bob-secret-000002"
	sc = "carol-secret-0003"
)



func TestFullRound(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(host))
	id := Open(cross(cur), "Friday at the Copper Kettle", 50, 20, "")
	for _, c := range []struct {
		a address
		s string
	}{{alice, sa}, {bob, sb}, {carol, sc}} {
		testing.SetRealm(testing.NewUserRealm(c.a))
		Commit(cross(cur), id, fairpick.CommitmentFor(c.s, c.a))
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "only the host", func() { Close(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(host))
	Close(cross(cur), id)
	if Status(id) != "revealing" {
		t.Fatalf("status %s", Status(id))
	}
	for _, c := range []struct {
		a address
		s string
	}{{alice, sa}, {bob, sb}, {carol, sc}} {
		testing.SetRealm(testing.NewUserRealm(c.a))
		Reveal(cross(cur), id, c.s)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	picked := Settle(cross(cur), id)
	_, bought, _ := TabOf(picked)
	if bought != 1 {
		t.Fatalf("bought=%d", bought)
	}
	out := Render("table/1")
	if !strings.Contains(out, "buys the next round") || !strings.Contains(out, "Expected seed") {
		t.Fatalf("render missing result:\n%s", out)
	}
	if !strings.Contains(Render(""), "Recently settled") {
		t.Fatal("home render")
	}
}

func TestQuietPlayerPays(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(host))
	id := Open(cross(cur), "Quiz night", 50, 10, "")
	for _, c := range []struct {
		a address
		s string
	}{{alice, sa}, {bob, sb}, {carol, sc}} {
		testing.SetRealm(testing.NewUserRealm(c.a))
		Commit(cross(cur), id, fairpick.CommitmentFor(c.s, c.a))
	}
	testing.SetRealm(testing.NewUserRealm(host))
	Close(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, sa)
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, sb)
	uassert.AbortsContains(t, cur, "still open", func() { Settle(cross(cur), id) })
	testing.SkipHeights(11)
	picked := Settle(cross(cur), id)
	if picked != carol {
		t.Fatalf("quiet player should pay, got %s", picked)
	}
	_, _, dodged := TabOf(carol)
	if dodged < 1 {
		t.Fatal("dodge not recorded")
	}
	if !strings.Contains(Render("table/2"), "stayed quiet") {
		t.Fatal("render should explain")
	}
}

func TestAnyoneClosesAfterWindow(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(host))
	id := Open(cross(cur), "Lazy host", 5, 5, "")
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id, fairpick.CommitmentFor(sa, alice))
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id, fairpick.CommitmentFor(sb, bob))
	testing.SkipHeights(6)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "closed", func() { Commit(cross(cur), id, fairpick.CommitmentFor(sc, carol)) })
	Close(cross(cur), id) // carol is not host but the window passed
	if Status(id) != "revealing" {
		t.Fatal("should be revealing")
	}
}

func TestBadInput(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(host))
	uassert.AbortsContains(t, cur, "title", func() { Open(cross(cur), "", 5, 5, "") })
	uassert.AbortsContains(t, cur, "block windows", func() { Open(cross(cur), "x", 0, 5, "") })
	uassert.AbortsContains(t, cur, "no table", func() { Commit(cross(cur), 999, "00") })
	if !strings.Contains(Render("table/abc"), "Not found") {
		t.Fatal("bad path")
	}
}

func TestGuestListAndAbandon(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(host))
	list := alice.String() + "," + bob.String()
	id := Open(cross(cur), "Guests only", 20, 5, list)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "guest list", func() { Commit(cross(cur), id, fairpick.CommitmentFor(sc, carol)) })
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id, fairpick.CommitmentFor(sa, alice))
	testing.SetRealm(testing.NewUserRealm(host))
	uassert.AbortsContains(t, cur, "not every guest", func() { Close(cross(cur), id) })
	// a table nobody joins can be abandoned after its window, freeing the host slot
	empty := Open(cross(cur), "Nobody came", 3, 3, "")
	uassert.AbortsContains(t, cur, "still open", func() { Abandon(cross(cur), empty) })
	testing.SkipHeights(4)
	testing.SetRealm(testing.NewUserRealm(carol))
	Abandon(cross(cur), empty)
	if !strings.Contains(Render("table/"+itoa(empty)), "abandoned") {
		t.Fatal("abandoned table should say so")
	}
}

func TestHostLimit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	Open(cross(cur), "c1", 50, 5, "")
	Open(cross(cur), "c2", 50, 5, "")
	Open(cross(cur), "c3", 50, 5, "")
	uassert.AbortsContains(t, cur, "3 open tables", func() { Open(cross(cur), "c4", 50, 5, "") })
}

func TestBadSecretAndLateReveal(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(host))
	id := Open(cross(cur), "Edge cases", 50, 3, "")
	bad := "has|a-pipe-in-it-000"
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id, fairpick.CommitmentFor(bad, alice))
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id, fairpick.CommitmentFor(sb, bob))
	testing.SetRealm(testing.NewUserRealm(carol))
	Commit(cross(cur), id, fairpick.CommitmentFor(sc, carol))
	testing.SetRealm(testing.NewUserRealm(host))
	Close(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "16-128", func() { Reveal(cross(cur), id, bad) })
	testing.SkipHeights(4)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "reveal phase", func() { Reveal(cross(cur), id, sb) })
	// nobody revealed in time, so all three are quiet candidates
	picked := Settle(cross(cur), id)
	if picked != alice && picked != bob && picked != carol {
		t.Fatal("pick must be a player")
	}
	uassert.AbortsContains(t, cur, "already settled", func() { Settle(cross(cur), id) })
}

func itoa(i int) string { return strconv.Itoa(i) }
