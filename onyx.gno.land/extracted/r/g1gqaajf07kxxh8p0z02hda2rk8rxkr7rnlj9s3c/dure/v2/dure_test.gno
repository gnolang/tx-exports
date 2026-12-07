package dure

import (
	"chain"
	"chain/banker"
	"crypto/bech32"
	"strings"
	"testing"
	"time"

	"gno.land/p/g1gqaajf07kxxh8p0z02hda2rk8rxkr7rnlj9s3c/durecore"
)

// ---------------------------------------------------------------- helpers
//
// Gno's testing.SetRealm patches the frame that calls it, so a helper that
// switches the caller must also make the crossing call itself; a test function
// switches its own caller inline. Every helper below is written with that rule.

// addrOf builds a real g1 address from a short label so the tests use valid
// bech32 checksums instead of magic strings.
func addrOf(label string) address {
	buf := make([]byte, 20)
	copy(buf, []byte(label))
	enc, err := bech32.EncodeFromBase256("g", buf)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

// realmAddr is this realm's own account address. In a test, `cur` is the frame's
// realm value and testing.SetRealm rewrites it to the user, so the address the
// coins must be issued to has to be named explicitly.
var realmAddr = chain.PackageAddress("gno.land/r/g1gqaajf07kxxh8p0z02hda2rk8rxkr7rnlj9s3c/dure/v2")

func reset() {
	circles = nil
	nextID = 1
}

// coinsOf is the coin envelope one round contribution carries.
func coinsOf(amount int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin(Denom, amount))
}

func balanceOf(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, Denom)
}

// openCircle creates a three member circle of 2 GNOT per round with a one
// minute round, has everybody join, and starts it. alice organizes, seat 1.
func openCircle(cur realm, t *testing.T, alice, bob, carol address) *Circle {
	members := alice.String() + "," + bob.String() + "," + carol.String()

	testing.SetRealm(testing.NewUserRealm(alice))
	if _, err := CreateCircle(cross(cur), "Friday savers", members, 2000000, 60); err != nil {
		t.Fatalf("create: %v", err)
	}
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := Join(cross(cur), 1); err != nil {
		t.Fatalf("bob join: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	if err := Join(cross(cur), 1); err != nil {
		t.Fatalf("carol join: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if err := Start(cross(cur), 1); err != nil {
		t.Fatalf("start: %v", err)
	}
	return circles[0]
}

// ---------------------------------------------------------------- creation

func TestCreateCircle(cur realm, t *testing.T) {
	reset()
	alice, bob, carol := addrOf("ca"), addrOf("cb"), addrOf("cc")
	members := alice.String() + "," + bob.String() + "," + carol.String()

	testing.SetRealm(testing.NewUserRealm(alice))
	id, err := CreateCircle(cross(cur), "  부산 5인 계  ", members, 2000000, 3600)
	if err != nil {
		t.Fatalf("create: %v", err)
	}
	if id != 1 {
		t.Fatalf("first circle must be id 1, got %d", id)
	}
	c := circles[0]
	if c.Name != "부산 5인 계" {
		t.Fatalf("name was not cleaned: %q", c.Name)
	}
	if c.Status != StatusOpen || c.Round != 0 {
		t.Fatal("a new circle is open and before round 1")
	}
	if !c.Seats[0].Joined {
		t.Fatal("the organizer is in the circle, so their seat must be joined")
	}
	if c.Seats[1].Joined || c.Seats[2].Joined {
		t.Fatal("other members must join themselves")
	}
	if c.Seats[0].Addr != alice {
		t.Fatal("payout order must follow the member list")
	}
	if CircleCount() != 1 {
		t.Fatalf("CircleCount = %d", CircleCount())
	}
}

func TestCreateCircleRejectsBadInput(cur realm, t *testing.T) {
	reset()
	alice, bob, carol := addrOf("ra"), addrOf("rb"), addrOf("rc")
	testing.SetRealm(testing.NewUserRealm(alice))

	if _, err := CreateCircle(cross(cur), "outsiders", bob.String()+","+carol.String(), 2000000, 3600); err == nil {
		t.Fatal("an organizer who is not a member must be rejected")
	}
	if _, err := CreateCircle(cross(cur), "solo", alice.String(), 2000000, 3600); err == nil {
		t.Fatal("a one member circle must be rejected")
	}
	if _, err := CreateCircle(cross(cur), "free money", alice.String()+","+bob.String(), 0, 3600); err == nil {
		t.Fatal("a zero contribution must be rejected")
	}
	if _, err := CreateCircle(cross(cur), "blink", alice.String()+","+bob.String(), 2000000, 5); err == nil {
		t.Fatal("a five second round must be rejected")
	}
	if _, err := CreateCircle(cross(cur), "   ", alice.String()+","+bob.String(), 2000000, 3600); err == nil {
		t.Fatal("a blank name must be rejected")
	}
	if _, err := CreateCircle(cross(cur), "twice", alice.String()+","+alice.String(), 2000000, 3600); err == nil {
		t.Fatal("a duplicated member must be rejected")
	}
	if CircleCount() != 0 {
		t.Fatalf("a rejected circle must not be stored, count = %d", CircleCount())
	}
}

// ---------------------------------------------------------------- joining

func TestJoinAndStart(cur realm, t *testing.T) {
	reset()
	alice, bob, carol := addrOf("ja"), addrOf("jb"), addrOf("jc")
	outsider := addrOf("jout")

	testing.SetRealm(testing.NewUserRealm(alice))
	if _, err := CreateCircle(cross(cur), "joiners", alice.String()+","+bob.String()+","+carol.String(), 2000000, 3600); err != nil {
		t.Fatalf("create: %v", err)
	}

	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := Join(cross(cur), 1); err != nil {
		t.Fatalf("join: %v", err)
	}
	if !circles[0].Seats[1].Joined {
		t.Fatal("bob's join was not recorded")
	}
	if err := Join(cross(cur), 1); err != ErrAlreadyJoined {
		t.Fatalf("joining twice must fail, got %v", err)
	}
	if err := Start(cross(cur), 1); err != ErrNotOrganizer && err != ErrNotAllJoined {
		t.Fatalf("a member cannot start while carol is missing, got %v", err)
	}

	testing.SetRealm(testing.NewUserRealm(outsider))
	if err := Join(cross(cur), 1); err != durecore.ErrNotMember {
		t.Fatalf("a stranger must not join, got %v", err)
	}

	testing.SetRealm(testing.NewUserRealm(carol))
	if err := Join(cross(cur), 1); err != nil {
		t.Fatalf("carol join: %v", err)
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	if err := Start(cross(cur), 1); err != ErrNotOrganizer {
		t.Fatalf("only the organizer starts, got %v", err)
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	if err := Start(cross(cur), 1); err != nil {
		t.Fatalf("start: %v", err)
	}
	c := circles[0]
	if c.Status != StatusActive || c.Round != 1 {
		t.Fatal("the circle must be running round 1")
	}
	if c.Deadline != c.StartedAt+3600 {
		t.Fatal("the deadline is one round after the start")
	}
	if err := Start(cross(cur), 1); err != ErrAlreadyActive {
		t.Fatalf("starting twice must fail, got %v", err)
	}
}

// ---------------------------------------------------------------- money

func TestFullRoundPaysTheRecipient(cur realm, t *testing.T) {
	reset()
	alice, bob, carol := addrOf("pa"), addrOf("pb"), addrOf("pc")
	c := openCircle(cur, t, alice, bob, carol)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coinsOf(2000000))
	testing.IssueCoins(realmAddr, coinsOf(2000000))
	Contribute(cross(cur), 1)
	if c.Collected != 2000000 {
		t.Fatalf("collected after one payment = %d", c.Collected)
	}
	if len(c.History) != 0 {
		t.Fatal("the pot must not move before everybody has paid")
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coinsOf(2000000))
	testing.IssueCoins(realmAddr, coinsOf(2000000))
	Contribute(cross(cur), 1)

	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(coinsOf(2000000))
	testing.IssueCoins(realmAddr, coinsOf(2000000))
	Contribute(cross(cur), 1)

	if len(c.History) != 1 {
		t.Fatalf("one round must settle, history = %d", len(c.History))
	}
	log := c.History[0]
	if log.Recipient != alice {
		t.Fatal("round 1 pays seat 1, the organizer")
	}
	if log.Pot != 6000000 {
		t.Fatalf("pot = %d", log.Pot)
	}
	if !log.OnTime || len(log.Missed) != 0 {
		t.Fatal("everybody paid, so nobody is marked and the round was on time")
	}
	if got := balanceOf(alice); got != 6000000 {
		t.Fatalf("alice received %d, want 6000000", got)
	}
	if got := balanceOf(realmAddr); got != 0 {
		t.Fatalf("the realm must not keep the pot, holds %d", got)
	}
	if c.Round != 2 {
		t.Fatalf("the circle must move to round 2, got %d", c.Round)
	}
	if c.Collected != 0 || len(c.Payers) != 0 {
		t.Fatal("the next round must start empty")
	}
	for i, s := range c.Seats {
		if s.Paid != 1 || s.Missed != 0 {
			t.Fatalf("seat %d record is paid=%d missed=%d", i, s.Paid, s.Missed)
		}
	}
}

func TestSettleAfterDeadline(cur realm, t *testing.T) {
	reset()
	alice, bob, carol := addrOf("sa"), addrOf("sb"), addrOf("sc")
	c := openCircle(cur, t, alice, bob, carol)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(coinsOf(2000000))
	testing.IssueCoins(realmAddr, coinsOf(2000000))
	Contribute(cross(cur), 1)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(coinsOf(2000000))
	testing.IssueCoins(realmAddr, coinsOf(2000000))
	Contribute(cross(cur), 1)

	testing.SetOriginSend(chain.Coins{})
	if err := Settle(cross(cur), 1); err != ErrNotDue {
		t.Fatalf("settling before the deadline must fail, got %v", err)
	}

	// Each height adds five seconds, so a 60 second round passes after 13 blocks.
	testing.SkipHeights(13)

	// Anybody may settle, not only the organizer: bob calls it, alice receives.
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := Settle(cross(cur), 1); err != nil {
		t.Fatalf("settle: %v", err)
	}

	if len(c.History) != 1 {
		t.Fatalf("the round must settle, history = %d", len(c.History))
	}
	log := c.History[0]
	if log.Pot != 4000000 {
		t.Fatalf("pot = %d, want the 4 GNOT that was collected", log.Pot)
	}
	if log.OnTime || len(log.Missed) != 1 || log.Missed[0] != carol {
		t.Fatal("carol must be recorded as the member who missed the round")
	}
	if got := balanceOf(alice); got != 4000000 {
		t.Fatalf("alice received %d, want 4000000", got)
	}
	if c.Seats[2].Missed != 1 || c.Seats[2].Paid != 0 {
		t.Fatal("carol's record must show one missed round")
	}
	if c.Round != 2 || c.Status != StatusActive {
		t.Fatal("the circle must move to round 2")
	}
	paid, missed, inCircles := Record(carol)
	if paid != 0 || missed != 1 || inCircles != 1 {
		t.Fatalf("Record(carol) = paid %d, missed %d, circles %d", paid, missed, inCircles)
	}
}

func TestLastRoundFinishesTheCircle(cur realm, t *testing.T) {
	reset()
	alice, bob := addrOf("la"), addrOf("lb")

	testing.SetRealm(testing.NewUserRealm(alice))
	if _, err := CreateCircle(cross(cur), "duo", alice.String()+","+bob.String(), 1000000, 60); err != nil {
		t.Fatalf("create: %v", err)
	}
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := Join(cross(cur), 1); err != nil {
		t.Fatalf("join: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if err := Start(cross(cur), 1); err != nil {
		t.Fatalf("start: %v", err)
	}
	c := circles[0]

	for round := 1; round <= 2; round++ {
		testing.SetRealm(testing.NewUserRealm(alice))
		testing.SetOriginSend(coinsOf(1000000))
		testing.IssueCoins(realmAddr, coinsOf(1000000))
		Contribute(cross(cur), 1)
		testing.SetRealm(testing.NewUserRealm(bob))
		testing.SetOriginSend(coinsOf(1000000))
		testing.IssueCoins(realmAddr, coinsOf(1000000))
		Contribute(cross(cur), 1)
	}

	if c.Status != StatusDone {
		t.Fatalf("after every seat received once the circle is done, got %s", c.Status)
	}
	if len(c.History) != 2 {
		t.Fatalf("history = %d", len(c.History))
	}
	if c.History[0].Recipient != alice || c.History[1].Recipient != bob {
		t.Fatal("payout order must be the member order")
	}
	if got := TotalMoved(); got != 4000000 {
		t.Fatalf("TotalMoved = %d", got)
	}
}

func TestCancelOnlyBeforeStart(cur realm, t *testing.T) {
	reset()
	alice, bob := addrOf("xa"), addrOf("xb")

	testing.SetRealm(testing.NewUserRealm(alice))
	if _, err := CreateCircle(cross(cur), "maybe", alice.String()+","+bob.String(), 1000000, 60); err != nil {
		t.Fatalf("create: %v", err)
	}

	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := Cancel(cross(cur), 1); err != ErrNotOrganizer {
		t.Fatalf("a member who is not the organizer cannot cancel, got %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if err := Cancel(cross(cur), 1); err != nil {
		t.Fatalf("cancel: %v", err)
	}
	if circles[0].Status != StatusCancelled {
		t.Fatal("the circle must be cancelled")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := Join(cross(cur), 1); err != ErrNotOpen {
		t.Fatalf("a cancelled circle must not accept joins, got %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if err := Start(cross(cur), 1); err != ErrAlreadyActive {
		t.Fatalf("a cancelled circle must not start, got %v", err)
	}
}

// ---------------------------------------------------------------- rejections
//
// A rejected payment reverts the whole transaction, which a test cannot catch
// across a realm boundary, so the rules behind the panic are tested directly
// here. The revert itself is exercised on the testnet.

func TestContributionGuards(cur realm, t *testing.T) {
	reset()
	alice, bob, carol := addrOf("ga"), addrOf("gb"), addrOf("gc")
	outsider := addrOf("gout")
	c := openCircle(cur, t, alice, bob, carol)
	now := time.Now().Unix()

	if err := contributionError(c, bob, now); err != nil {
		t.Fatalf("a member inside the round must be allowed to pay: %v", err)
	}
	if err := contributionError(c, outsider, now); err != durecore.ErrNotMember {
		t.Fatalf("a stranger must be refused, got %v", err)
	}

	c.Payers = append(c.Payers, bob)
	if err := contributionError(c, bob, now); err == nil {
		t.Fatal("a second payment in the same round must be refused")
	}
	if err := contributionError(c, alice, c.Deadline+1); err == nil {
		t.Fatal("a payment after the deadline must be refused")
	}

	c.Status = StatusDone
	if err := contributionError(c, alice, now); err != ErrNotRunning {
		t.Fatalf("a finished circle must be refused, got %v", err)
	}
	c.Status = StatusCancelled
	if err := contributionError(c, alice, now); err != ErrNotRunning {
		t.Fatal("a cancelled circle must be refused")
	}
}

func TestPaymentMatches(t *testing.T) {
	if !paymentMatches(chain.NewCoins(chain.NewCoin(Denom, 2000000)), 2000000) {
		t.Fatal("the exact amount must be accepted")
	}
	if paymentMatches(chain.NewCoins(chain.NewCoin(Denom, 1999999)), 2000000) {
		t.Fatal("an underpayment must be refused")
	}
	if paymentMatches(chain.NewCoins(chain.NewCoin(Denom, 4000000)), 2000000) {
		t.Fatal("an overpayment must be refused, not silently kept")
	}
	if paymentMatches(chain.Coins{}, 2000000) {
		t.Fatal("a call without coins must be refused")
	}
	if paymentMatches(chain.NewCoins(chain.NewCoin("other", 2000000)), 2000000) {
		t.Fatal("another denom must be refused")
	}
	two := chain.Coins{chain.NewCoin(Denom, 1000000), chain.NewCoin("other", 1000000)}
	if paymentMatches(two, 2000000) {
		t.Fatal("a mixed envelope must be refused")
	}
}

// ---------------------------------------------------------------- rendering

func TestRender(cur realm, t *testing.T) {
	reset()
	alice, bob, carol := addrOf("va"), addrOf("vb"), addrOf("vc")

	empty := Render("")
	if !strings.Contains(empty, "Dure") || !strings.Contains(empty, "No circles yet") {
		t.Fatal("the empty index must explain the project and the first circle")
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	if _, err := CreateCircle(cross(cur), "Render & <Test>", alice.String()+","+bob.String()+","+carol.String(), 2000000, 60); err != nil {
		t.Fatalf("create: %v", err)
	}
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(bob))
	if err := Join(cross(cur), 1); err != nil {
		t.Fatalf("join: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	if err := Join(cross(cur), 1); err != nil {
		t.Fatalf("join: %v", err)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if err := Start(cross(cur), 1); err != nil {
		t.Fatalf("start: %v", err)
	}
	testing.SetOriginSend(coinsOf(2000000))
	testing.IssueCoins(realmAddr, coinsOf(2000000))
	Contribute(cross(cur), 1)

	home := Render("")
	// Names are escaped for markdown, so the ampersand arrives backslashed.
	for _, want := range []string{"Render \\&", "running", "Member reputation", "CreateCircle"} {
		if !strings.Contains(home, want) {
			t.Fatalf("index is missing %q", want)
		}
	}
	if strings.Contains(home, "<Test>") {
		t.Fatal("a circle name must be escaped before it reaches markdown")
	}

	page := Render("circle/1")
	for _, want := range []string{"Round 1 of 3", "Members", "Payout order", "Contribute"} {
		if !strings.Contains(page, want) {
			t.Fatalf("circle page is missing %q", want)
		}
	}

	member := Render("member/" + bob.String())
	for _, want := range []string{"Trust", "Render \\&"} {
		if !strings.Contains(member, want) {
			t.Fatalf("member page is missing %q", want)
		}
	}

	if !strings.Contains(Render("help"), "How a round works") {
		t.Fatal("the help page is missing")
	}
	if !strings.Contains(Render("circle/99"), "Not found") {
		t.Fatal("an unknown circle must render a not-found page")
	}
	if !strings.Contains(Render("member/nope"), "Not found") {
		t.Fatal("an invalid address must render a not-found page")
	}
}
