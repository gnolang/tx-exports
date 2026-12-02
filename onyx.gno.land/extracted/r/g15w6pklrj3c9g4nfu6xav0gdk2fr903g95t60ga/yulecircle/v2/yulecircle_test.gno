package yulecircle

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
)

// These addresses are the official testutils.TestAddress values for
// "alice", "bob", and "charly" from gnolang/gno examples (atomicswap tests).
var (
	alice  = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	bob    = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu")
	charly = address("g1vd5xzunv09047h6lta047h6lta047h6lhsyveh")
)

const testDeposit int64 = 1_000_000

func pkgAddr() address {
	return chain.PackageAddress("gno.land/r/dev/yulecircle")
}

func reset() {
	allCircles = []*Circle{nil}
}

func fundRealm() {
	testing.IssueCoins(pkgAddr(), chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))
}

func futureDeadlines() (int64, int64, int64) {
	now := time.Now().Unix()
	return now + 3600, now + 7200, now + 10800
}

func pay(addr address) {
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", testDeposit)))
}

func openThree(cur realm) int {
	fundRealm()
	s, r, cdl := futureDeadlines()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateCircle(cross(cur), "Office party", testDeposit, s, r, cdl)
	pay(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), id, "Alice", "tea", CommitOf("nonce-alice"))
	pay(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), id, "Bob", "book", CommitOf("nonce-bob"))
	pay(charly)
	testing.SetRealm(testing.NewUserRealm(charly))
	Join(cross(cur), id, "Charly", "socks", CommitOf("nonce-charly"))
	return id
}

func closeAndRevealThree(cur realm, id int) {
	testing.SetRealm(testing.NewUserRealm(alice))
	CloseSignup(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, "nonce-alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, "nonce-bob")
	testing.SetRealm(testing.NewUserRealm(charly))
	Reveal(cross(cur), id, "nonce-charly")
}

func TestCreateAndJoin(cur realm, t *testing.T) {
	reset()
	id := openThree(cur)
	if id != 1 {
		t.Fatalf("id: got %d want 1", id)
	}
	if Status(id) != statusOpen {
		t.Fatalf("status: %s", Status(id))
	}
	if MemberCount(id) != 3 {
		t.Fatalf("members: %d", MemberCount(id))
	}
	if Organizer(id) != alice {
		t.Fatalf("organizer")
	}
	pay(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "already joined", func() {
		Join(cross(cur), id, "Bobby", "", CommitOf("x"))
	})
}

func TestWrongDepositRejected(cur realm, t *testing.T) {
	reset()
	fundRealm()
	s, r, cdl := futureDeadlines()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateCircle(cross(cur), "Party", testDeposit, s, r, cdl)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1)))
	uassert.AbortsWithMessage(t, cur, "must send exactly the deposit in ugnot", func() {
		Join(cross(cur), id, "Bob", "", CommitOf("nonce-bob"))
	})
}

func TestLeaveRefunds(cur realm, t *testing.T) {
	reset()
	id := openThree(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	Leave(cross(cur), id)
	if MemberCount(id) != 2 {
		t.Fatalf("members after leave: %d", MemberCount(id))
	}
}

func TestCodeRealmCannotJoin(cur realm, t *testing.T) {
	reset()
	fundRealm()
	s, r, cdl := futureDeadlines()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateCircle(cross(cur), "Party", testDeposit, s, r, cdl)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/dev/wrapper"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", testDeposit)))
	uassert.AbortsWithMessage(t, cur, "only a direct user call is allowed", func() {
		Join(cross(cur), id, "Evil", "", CommitOf("nonce"))
	})
}

func TestDrawIsSingleCycle(cur realm, t *testing.T) {
	reset()
	id := openThree(cur)
	closeAndRevealThree(cur, id)
	testing.SetRealm(testing.NewUserRealm(alice))
	Draw(cross(cur), id)
	if Status(id) != statusDrawn {
		t.Fatalf("status %s", Status(id))
	}
	n := MemberCount(id)
	seen := make([]bool, n)
	start := 0
	curIdx := start
	for step := 0; step < n; step++ {
		to := allCircles[id].assignment[curIdx]
		if to == curIdx {
			t.Fatalf("self-assignment at %d", curIdx)
		}
		if seen[to] {
			t.Fatalf("not a single cycle, repeated %d", to)
		}
		seen[to] = true
		curIdx = to
	}
	if curIdx != start {
		t.Fatalf("did not return to start")
	}
	// everyone gives and receives once
	for i := 0; i < n; i++ {
		if !seen[i] {
			t.Fatalf("member %d not visited", i)
		}
	}
	_, name := Gifttee(id, alice)
	if name == "Alice" {
		t.Fatalf("alice assigned to self")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	toAddr, toName := MyAssignment(cross(cur), id)
	if toName == "" || toAddr == alice {
		t.Fatalf("MyAssignment: %s %s", toAddr.String(), toName)
	}
}

func TestBadRevealRejected(cur realm, t *testing.T) {
	reset()
	id := openThree(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	CloseSignup(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "nonce does not match commit", func() {
		Reveal(cross(cur), id, "wrong-nonce")
	})
}

func TestDrawBeforeAllRevealsRejected(cur realm, t *testing.T) {
	reset()
	id := openThree(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	CloseSignup(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, "nonce-alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, "nonce-bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "not every member has revealed", func() {
		Draw(cross(cur), id)
	})
}

func TestConfirmRefundsSanta(cur realm, t *testing.T) {
	reset()
	id := openThree(cur)
	closeAndRevealThree(cur, id)
	testing.SetRealm(testing.NewUserRealm(alice))
	Draw(cross(cur), id)

	// Charly confirms; refunds whoever was assigned to give to Charly.
	testing.SetRealm(testing.NewUserRealm(charly))
	ConfirmReceived(cross(cur), id)
	if !ReceivedGift(id, charly) {
		t.Fatalf("charly should have confirmed")
	}
	santaAddr := MemberAt(id, santaIndex(allCircles[id], memberIndex(allCircles[id], charly)))
	if DepositOf(id, santaAddr) != 0 {
		t.Fatalf("santa deposit should be returned")
	}
	uassert.AbortsWithMessage(t, cur, "already confirmed", func() {
		ConfirmReceived(cross(cur), id)
	})
}

func TestCancelAfterMissedReveals(cur realm, t *testing.T) {
	reset()
	id := openThree(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	CloseSignup(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, "nonce-alice")
	// Move the reveal deadline into the past the same way official
	// atomicswap tests expire a timelock: override the stored time.
	allCircles[id].revealDeadline = time.Now().Add(-1 * time.Second)
	testing.SetRealm(testing.NewUserRealm(bob))
	CancelIncomplete(cross(cur), id)
	if Status(id) != statusCancelled {
		t.Fatalf("status %s", Status(id))
	}
	if DepositOf(id, alice) != 0 || DepositOf(id, bob) != 0 || DepositOf(id, charly) != 0 {
		t.Fatalf("all deposits should be refunded")
	}
}

func TestResolveUnconfirmed(cur realm, t *testing.T) {
	reset()
	id := openThree(cur)
	closeAndRevealThree(cur, id)
	testing.SetRealm(testing.NewUserRealm(alice))
	Draw(cross(cur), id)
	allCircles[id].confirmDeadline = time.Now().Add(-1 * time.Second)

	// Award alice's deposit to her gifttee (treat alice as a ghost).
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "only the organizer can resolve", func() {
		ResolveUnconfirmed(cross(cur), id, alice, false)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	ResolveUnconfirmed(cross(cur), id, alice, false)
	if DepositOf(id, alice) != 0 {
		t.Fatalf("alice deposit should be gone")
	}
}

func asThisRealm() {
	// Render/qrender run with this realm as current. After SetRealm(user)
	// in a test, switch back so links match a real gnoweb page.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/dev/yulecircle"))
}

func TestRenderListsCircleAndHidesPairs(cur realm, t *testing.T) {
	reset()
	id := openThree(cur)
	asThisRealm()
	home := Render("")
	if !strings.Contains(home, "Office party") {
		t.Fatalf("home missing circle name: %s", home)
	}
	page := Render("c/1")
	if !strings.Contains(page, "Alice") || !strings.Contains(page, "open") {
		t.Fatalf("circle page: %s", page)
	}
	if strings.Contains(page, "gives a gift to") {
		t.Fatalf("open circle should not show assignments")
	}
	closeAndRevealThree(cur, id)
	testing.SetRealm(testing.NewUserRealm(alice))
	Draw(cross(cur), id)
	asThisRealm()
	toAddr, toName := Gifttee(id, alice)
	assign := Render("c/1/for/" + alice.String())
	if !strings.Contains(assign, toName) || !strings.Contains(assign, toAddr.String()) {
		t.Fatalf("assignment page: %s", assign)
	}
	// Public circle page still should not list the pairs themselves.
	drawn := Render("c/1")
	if strings.Contains(drawn, "gives a gift to") {
		t.Fatalf("circle page leaked assignments: %s", drawn)
	}
}

func TestCloseSignupNeedsThree(cur realm, t *testing.T) {
	reset()
	fundRealm()
	s, r, cdl := futureDeadlines()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateCircle(cross(cur), "Tiny", testDeposit, s, r, cdl)
	pay(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), id, "Alice", "", CommitOf("nonce-alice"))
	pay(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), id, "Bob", "", CommitOf("nonce-bob"))
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "need at least 3 members", func() {
		CloseSignup(cross(cur), id)
	})
}

func TestCommitOfStable(t *testing.T) {
	got := CommitOf("nonce-alice")
	if len(got) != 64 {
		t.Fatalf("len %d", len(got))
	}
	if CommitOf("nonce-alice") != got {
		t.Fatalf("not stable")
	}
	if CommitOf("nonce-bob") == got {
		t.Fatalf("collided")
	}
}

func TestInvalidDeadlines(cur realm, t *testing.T) {
	reset()
	now := time.Now().Unix()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "signup deadline must be in the future", func() {
		CreateCircle(cross(cur), "X", testDeposit, now-10, now+100, now+200)
	})
	uassert.AbortsWithMessage(t, cur, "reveal deadline must be after signup deadline", func() {
		CreateCircle(cross(cur), "X", testDeposit, now+100, now+50, now+200)
	})
}

func TestRenderLinksUseRealmPath(cur realm, t *testing.T) {
	reset()
	id := openThree(cur)
	asThisRealm()
	pkg := unsafe.CurrentRealm().PkgPath()
	want := strings.TrimPrefix(pkg, "gno.land")
	if want != "/r/dev/yulecircle" {
		t.Fatalf("pkg path %q -> base %q, want /r/dev/yulecircle", pkg, want)
	}
	if basePath() != want {
		t.Fatalf("basePath() = %q, want %q", basePath(), want)
	}
	home := Render("")
	circleLink := want + ":c/" + strconv.Itoa(id)
	if !strings.Contains(home, "]("+circleLink+")") {
		t.Fatalf("home missing link %s\n%s", circleLink, home)
	}
	page := Render("c/" + strconv.Itoa(id))
	if !strings.Contains(page, "]("+want+")") {
		t.Fatalf("circle page missing home link %s\n%s", want, page)
	}
	closeAndRevealThree(cur, id)
	testing.SetRealm(testing.NewUserRealm(alice))
	Draw(cross(cur), id)
	// SetRealm must run in this function so it mutates this frame's cur,
	// which unsafe.CurrentRealm() (used by Render) then observes.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/dev/yulecircle"))
	if basePath() != want {
		t.Fatalf("basePath after draw = %q, want %q (pkg %q)", basePath(), want, unsafe.CurrentRealm().PkgPath())
	}
	assign := Render("c/" + strconv.Itoa(id) + "/for/" + alice.String())
	back := want + ":c/" + strconv.Itoa(id)
	if !strings.Contains(assign, "]("+back+")") {
		t.Fatalf("assignment page missing back link %s\n%s", back, assign)
	}
}
