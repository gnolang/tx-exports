package circleledger

import (
	"chain"
	"strings"
	"testing"
)

const (
	alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob   = address("g17m4ga9t9dxn8uf06p3cahdavzfexe33ecg8v2s")
	carol = address("g1fe2mh7k7g92mmtp9tkxdzveea9rkt3ksw9ca9c")
	dave  = address("g1xpsc0mtzh3ypw30mtq4hu0zuujj5f84xwx2tpe")
)

func reset() {
	circles = nil
	stats = nil
	events = nil
}

func asUser(cur realm, who address) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(nil)
}

// payAs simulates a wallet call with coins attached: the realm is credited
// the way a real -send would credit it, and OriginSend reports the amount.
func payAs(cur realm, who address, amount int64) {
	coins := chain.NewCoins(chain.NewCoin(denom, amount))
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1yfw3upppgepahra50lkyrtthc95t0rvpwutmd5/circleledger"), coins)
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(coins)
}

func mustPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	if revive(fn) == nil {
		t.Fatalf("%s: expected panic", label)
	}
}

func TestFullCircleLifecycle(cur realm, t *testing.T) {
	reset()
	asUser(cur, alice)
	id := CreateCircle(cross(cur), "Market Women Ajo", 100000, 3)
	asUser(cur, bob)
	if pos := JoinCircle(cross(cur), id, "Bob"); pos != 2 {
		t.Fatalf("bob position = %d, want 2", pos)
	}
	asUser(cur, carol)
	JoinCircle(cross(cur), id, "Carol")
	asUser(cur, alice)
	StartCircle(cross(cur), id)

	// Round 1: pot to alice.
	payAs(cur, alice, 100000)
	Contribute(cross(cur), id)
	payAs(cur, bob, 100000)
	Contribute(cross(cur), id)
	payAs(cur, carol, 100000)
	msg := Contribute(cross(cur), id)
	if !strings.Contains(msg, "pot paid") {
		t.Fatalf("round 1 result: %s", msg)
	}
	if got := MemberInfo(alice); !strings.Contains(got, "potsReceived=1") {
		t.Fatalf("alice stats: %s", got)
	}

	// Rounds 2 and 3: pots to bob, then carol; circle completes.
	for round := 0; round < 2; round++ {
		for _, m := range []address{alice, bob, carol} {
			payAs(cur, m, 100000)
			Contribute(cross(cur), id)
		}
	}
	if circles[0].Status != statusDone {
		t.Fatalf("status = %s, want completed", circles[0].Status)
	}
	if circles[0].TotalPaidOut != 900000 {
		t.Fatalf("totalPaidOut = %d, want 900000", circles[0].TotalPaidOut)
	}
	for _, m := range []address{alice, bob, carol} {
		if got := MemberInfo(m); !strings.Contains(got, "contributions=3") ||
			!strings.Contains(got, "circlesCompleted=1") {
			t.Fatalf("stats for %s: %s", string(m), got)
		}
	}
}

func TestGuards(cur realm, t *testing.T) {
	reset()
	asUser(cur, alice)
	mustPanic(t, "zero contribution", func() { CreateCircle(cross(cur), "X", 0, 3) })
	mustPanic(t, "too few members", func() { CreateCircle(cross(cur), "X", 100, 2) })
	id := CreateCircle(cross(cur), "Guards", 50000, 3)

	asUser(cur, bob)
	JoinCircle(cross(cur), id, "Bob")
	mustPanic(t, "double join", func() { JoinCircle(cross(cur), id, "Bob again") })
	mustPanic(t, "non-organizer start", func() { StartCircle(cross(cur), id) })

	asUser(cur, alice)
	mustPanic(t, "start underfilled", func() { StartCircle(cross(cur), id) })
	asUser(cur, carol)
	JoinCircle(cross(cur), id, "Carol")
	asUser(cur, dave)
	mustPanic(t, "join full circle", func() { JoinCircle(cross(cur), id, "Dave") })

	asUser(cur, alice)
	StartCircle(cross(cur), id)
	asUser(cur, dave)
	mustPanic(t, "join after start", func() { JoinCircle(cross(cur), id, "Dave") })
	payAs(cur, dave, 50000)
	mustPanic(t, "non-member contribute", func() { Contribute(cross(cur), id) })
	payAs(cur, bob, 49999)
	mustPanic(t, "wrong amount", func() { Contribute(cross(cur), id) })
	payAs(cur, bob, 50000)
	Contribute(cross(cur), id)
	payAs(cur, bob, 50000)
	mustPanic(t, "double contribute", func() { Contribute(cross(cur), id) })
}

func TestDissolveRefundsCurrentRound(cur realm, t *testing.T) {
	reset()
	asUser(cur, alice)
	id := CreateCircle(cross(cur), "Refund Test", 200000, 3)
	asUser(cur, bob)
	JoinCircle(cross(cur), id, "Bob")
	asUser(cur, carol)
	JoinCircle(cross(cur), id, "Carol")
	asUser(cur, alice)
	StartCircle(cross(cur), id)
	payAs(cur, alice, 200000)
	Contribute(cross(cur), id)
	payAs(cur, bob, 200000)
	Contribute(cross(cur), id)

	asUser(cur, bob)
	mustPanic(t, "non-organizer dissolve", func() { DissolveCircle(cross(cur), id) })
	asUser(cur, alice)
	msg := DissolveCircle(cross(cur), id)
	if !strings.Contains(msg, "refunded 2") {
		t.Fatalf("dissolve result: %s", msg)
	}
	if circles[0].Status != statusDead || circles[0].PotHeld != 0 {
		t.Fatalf("after dissolve: status=%s pot=%d", circles[0].Status, circles[0].PotHeld)
	}
}

func TestLeaveBeforeStartAndRender(cur realm, t *testing.T) {
	reset()
	asUser(cur, alice)
	id := CreateCircle(cross(cur), "Render | Test #1", 1000000, 5)
	asUser(cur, bob)
	JoinCircle(cross(cur), id, "Bob")
	asUser(cur, alice)
	mustPanic(t, "organizer leave", func() { LeaveCircle(cross(cur), id) })
	asUser(cur, bob)
	LeaveCircle(cross(cur), id)
	if len(circles[0].Members) != 1 {
		t.Fatalf("members after leave = %d", len(circles[0].Members))
	}
	home := Render("")
	if !strings.Contains(home, "CircleLedger") || strings.Contains(home, "Render |") {
		t.Fatalf("index render not sanitized:\n%s", home)
	}
	detail := Render("circle/1")
	if !strings.Contains(detail, "Payout order") {
		t.Fatalf("detail render:\n%s", detail)
	}
	if !strings.Contains(Render("how"), "How CircleLedger works") {
		t.Fatal("how render missing")
	}
	if !strings.Contains(Render("circle/99"), "not found") {
		t.Fatal("missing circle render")
	}
}
