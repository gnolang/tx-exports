// Tests for the Arisan realm. Mirrors the 25 Foundry tests of the EVM
// version (~/workspace/aevum-qday/test/Arisan.t.sol), plus a Render test.
//
// NOTE on the test machine's coin model: `testing.SetOriginSend` only sets
// the send-envelope metadata — the machine does NOT move those coins from
// the caller to the realm. So a member's bank balance does not drop when
// they contribute in tests; only the payout leg moves real coins. Tests
// therefore assert balance *deltas* from payouts, and assert contributions
// through the realm's own accounting (RoundPot, HasContributed). The real
// coin flow (contribution leaving the member, pot arriving at the realm)
// is verified by the local demo on a live gnoland node instead.
// Test addresses are fixed bech32 addresses taken from the Gno
// atomicswap example tests.
package arisan

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"
)

const (
	contribution  = int64(10) // ugnot per round
	roundDuration = time.Hour
)

var (
	alice     = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	bob       = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	carol     = address("g1wdjkuer9wge97h6lta047h6lta047h6ltfacad")
	dave      = address("g1wfjkx6tsd9jkuapjta047h6lta047h6lducc3v")
	realmAddr = chain.PackageAddress("gno.land/r/arisan")
)

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func resetTestState() {
	circles = make(map[uint64]*Circle)
	nextCircleID = 1
	// Fund the realm so payouts can be sent (see the file header note).
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: Denom, Amount: 1000000}})
	testing.IssueCoins(alice, chain.Coins{{Denom: Denom, Amount: 1000000}})
	testing.IssueCoins(bob, chain.Coins{{Denom: Denom, Amount: 1000000}})
	testing.IssueCoins(carol, chain.Coins{{Denom: Denom, Amount: 1000000}})
	testing.IssueCoins(dave, chain.Coins{{Denom: Denom, Amount: 1000000}})
}

// NOTE on testing.SetRealm: X_setContext applies the override to the
// first non-"testing" frame below the testing frames — i.e. the frame
// that calls testing.SetRealm directly. So the caller must be set in the
// SAME function frame as the cross(cur) call that follows it. Every
// helper below does exactly that; never factor the SetRealm call out
// into its own helper.

// contributeAs contributes to the circle as the given member.
func contributeAs(cur realm, id uint64, member address) {
	testing.SetRealm(testing.NewUserRealm(member))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: contribution}})
	Contribute(cross(cur), id)
}

// joinAs joins the circle as the given member.
func joinAs(cur realm, id uint64, member address) {
	testing.SetRealm(testing.NewUserRealm(member))
	Join(cross(cur), id)
}

// threeMemberCircle creates a 3-member circle (alice creates, bob + carol
// join). Auto-starts when full.
func threeMemberCircle(cur realm) uint64 {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateCircle(cross(cur), "Arisan Keluarga", contribution, 3, roundDuration)
	joinAs(cur, id, bob)
	joinAs(cur, id, carol)
	return id
}

// createCircleAs creates a circle as the given member and returns its id.
func createCircleAs(cur realm, creator address, name string, contrib int64, maxMembers int, duration time.Duration) uint64 {
	testing.SetRealm(testing.NewUserRealm(creator))
	return CreateCircle(cross(cur), name, contrib, maxMembers, duration)
}

// startAs starts the circle as the given member.
func startAs(cur realm, id uint64, member address) {
	testing.SetRealm(testing.NewUserRealm(member))
	Start(cross(cur), id)
}

// cancelAs cancels the circle as the given member.
func cancelAs(cur realm, id uint64, member address) {
	testing.SetRealm(testing.NewUserRealm(member))
	Cancel(cross(cur), id)
}

// advanceAs advances the circle as the given member.
func advanceAs(cur realm, id uint64, member address) {
	testing.SetRealm(testing.NewUserRealm(member))
	AdvanceRound(cross(cur), id)
}

// advance advances the circle as dave (a non-member; anyone may advance).
func advance(cur realm, id uint64) {
	advanceAs(cur, id, dave)
}

// passDeadline moves the test machine's time past the current round deadline.
func passDeadline() {
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(roundDuration + time.Second)
	testing.SetContext(ctx)
}

// balance returns the ugnot balance of an address.
func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

func checkTrue(t *testing.T, cond bool, msg string) {
	if !cond {
		t.Fatalf("expected true: %s", msg)
	}
}

func checkEqInt(t *testing.T, got, want int64, msg string) {
	if got != want {
		t.Fatalf("%s: got %d, want %d", msg, got, want)
	}
}

func checkEqStr(t *testing.T, got, want string, msg string) {
	if got != want {
		t.Fatalf("%s: got %q, want %q", msg, got, want)
	}
}

func checkEqAddr(t *testing.T, got, want address, msg string) {
	if got != want {
		t.Fatalf("%s: got %s, want %s", msg, got.String(), want.String())
	}
}

// expectAbort asserts that fn aborts with exactly msg. It uses the
// revive() builtin: a plain recover() cannot catch a panic that unwinds
// across a realm boundary.
//
// CALLER RULE: fn must contain only the cross(cur) call. Set the caller
// (testing.SetRealm) and the send envelope (testing.SetOriginSend) in the
// test body BEFORE calling expectAbort: SetRealm mutates the calling
// frame's cur in place, and a SetRealm inside fn's closure touches a
// different frame's cur and is silently ignored.
func expectAbort(t *testing.T, msg string, fn func()) {
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected abort with %q, got none", msg)
	}
	gotMsg := ""
	if s, ok := r.(string); ok {
		gotMsg = s
	} else if err, ok := r.(error); ok {
		gotMsg = err.Error()
	} else {
		gotMsg = "non-string panic"
	}
	if gotMsg != msg {
		t.Fatalf("expected abort with %q, got %q", msg, gotMsg)
	}
}

// ---------------------------------------------------------------------------
// Happy path
// ---------------------------------------------------------------------------

func TestFullRotationThreeMembers(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur)
	checkEqStr(t, GetStatus(cross(cur), id), "Active", "status after auto-start")
	checkEqInt(t, int64(GetCurrentRound(cross(cur), id)), 1, "current round")

	aliceBefore := balance(alice)
	bobBefore := balance(bob)
	carolBefore := balance(carol)
	realmBefore := balance(realmAddr)

	// Round 1: everyone contributes (10 each), alice (member #0) gets 30.
	contributeAs(cur, id, alice)
	contributeAs(cur, id, bob)
	contributeAs(cur, id, carol)
	checkEqInt(t, GetCurrentPot(cross(cur), id), 30, "round 1 pot")
	checkTrue(t, CanAdvance(cross(cur), id), "round 1 can advance")
	AdvanceRound(cross(cur), id)
	checkEqAddr(t, GetRoundRecipient(cross(cur), id, 1), alice, "round 1 recipient")
	checkEqInt(t, GetRoundPayout(cross(cur), id, 1), 30, "round 1 payout")
	checkEqInt(t, GetCurrentPot(cross(cur), id), 0, "pot drained after round 1")
	checkEqInt(t, int64(GetCurrentRound(cross(cur), id)), 2, "round 2 starts")
	checkEqInt(t, balance(alice)-aliceBefore, 30, "alice net after round 1 (payout only in test machine)")

	// Round 2: bob (member #1) gets 30.
	contributeAs(cur, id, alice)
	contributeAs(cur, id, bob)
	contributeAs(cur, id, carol)
	AdvanceRound(cross(cur), id)
	checkEqAddr(t, GetRoundRecipient(cross(cur), id, 2), bob, "round 2 recipient")
	checkEqInt(t, balance(bob)-bobBefore, 30, "bob net after round 2")
	checkEqInt(t, GetCurrentPot(cross(cur), id), 0, "pot drained after round 2")

	// Round 3: carol (member #2) gets 30, circle finishes.
	contributeAs(cur, id, alice)
	contributeAs(cur, id, bob)
	contributeAs(cur, id, carol)
	AdvanceRound(cross(cur), id)
	checkEqAddr(t, GetRoundRecipient(cross(cur), id, 3), carol, "round 3 recipient")
	checkEqStr(t, GetStatus(cross(cur), id), "Finished", "status after final round")
	checkEqInt(t, GetTotalPaidOut(cross(cur), id), 90, "total paid out")
	checkEqInt(t, balance(carol)-carolBefore, 30, "carol net after round 3")
	// The realm paid out exactly what the rounds settled; nothing is stuck.
	checkEqInt(t, balance(realmAddr)-realmBefore, -90, "realm net after full rotation")
	checkEqInt(t, GetCurrentPot(cross(cur), id), 0, "pot is zero when finished")
}

func TestCreatorIsFirstMemberAndFirstRecipient(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur)
	members := GetMembers(cross(cur), id)
	checkEqAddr(t, members[0], alice, "creator is member #0")
	checkEqAddr(t, ScheduledRecipient(cross(cur), id), alice, "scheduled recipient round 1")
}

func TestAutoStartWhenFull(cur realm, t *testing.T) {
	resetTestState()
	id := createCircleAs(cur, alice, "Penuh", contribution, 2, roundDuration)
	checkEqStr(t, GetStatus(cross(cur), id), "Open", "status before full")
	joinAs(cur, id, bob)
	checkEqStr(t, GetStatus(cross(cur), id), "Active", "status after full")
	checkEqInt(t, int64(GetCurrentRound(cross(cur), id)), 1, "round 1 after auto-start")
}

func TestManualStartWithTwoMembers(cur realm, t *testing.T) {
	resetTestState()
	id := createCircleAs(cur, alice, "Manual", contribution, 3, roundDuration)
	joinAs(cur, id, bob)
	checkEqStr(t, GetStatus(cross(cur), id), "Open", "status before manual start")
	startAs(cur, id, alice)
	checkEqStr(t, GetStatus(cross(cur), id), "Active", "status after manual start")
	checkEqInt(t, int64(GetCurrentRound(cross(cur), id)), 1, "round 1 after manual start")
}

// ---------------------------------------------------------------------------
// Missed contributions
// ---------------------------------------------------------------------------

func TestMissedRecipientTurnSkipped(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur)
	// Round 1: all contribute, alice gets the pot.
	contributeAs(cur, id, alice)
	contributeAs(cur, id, bob)
	contributeAs(cur, id, carol)
	AdvanceRound(cross(cur), id)

	// Round 2: bob is the scheduled recipient but does NOT contribute.
	// alice and carol contribute; the deadline must pass (round is not
	// complete), then the pot (20) must skip bob and go to carol.
	contributeAs(cur, id, alice)
	contributeAs(cur, id, carol)
	passDeadline()
	carolBefore := balance(carol)
	bobBefore := balance(bob)
	AdvanceRound(cross(cur), id)
	checkEqAddr(t, GetRoundRecipient(cross(cur), id, 2), carol, "pot must skip the member who missed")
	checkEqInt(t, GetRoundPayout(cross(cur), id, 2), 20, "round 2 payout")
	checkEqInt(t, balance(carol)-carolBefore, 20, "carol receives the skipped pot")
	checkEqInt(t, balance(bob)-bobBefore, 0, "bob gets nothing this round")
	checkEqInt(t, int64(GetMissedRounds(cross(cur), id, bob)), 1, "bob missed 1 round")
	checkEqInt(t, GetCurrentPot(cross(cur), id), 0, "pot drained after skipped round")

	// Round 3: bob is back in; all contribute, carol (scheduled) gets 30.
	contributeAs(cur, id, alice)
	contributeAs(cur, id, bob)
	contributeAs(cur, id, carol)
	AdvanceRound(cross(cur), id)
	checkEqAddr(t, GetRoundRecipient(cross(cur), id, 3), carol, "round 3 recipient")
	checkEqStr(t, GetStatus(cross(cur), id), "Finished", "status after final round")
}

func TestNobodyContributesRoundAdvancesWithNoPayout(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur)
	passDeadline()
	checkTrue(t, CanAdvance(cross(cur), id), "can advance after deadline")
	AdvanceRound(cross(cur), id)
	checkEqAddr(t, GetRoundRecipient(cross(cur), id, 1), address(""), "no recipient when nobody contributes")
	checkEqInt(t, GetRoundPayout(cross(cur), id, 1), 0, "no payout when nobody contributes")
	checkEqInt(t, int64(GetCurrentRound(cross(cur), id)), 2, "round advances")
	checkEqStr(t, GetStatus(cross(cur), id), "Active", "still active")
}

func TestContributionAfterDeadlineStillCounts(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur)
	passDeadline()
	// Late contribution before anyone advances the round.
	contributeAs(cur, id, alice)
	checkTrue(t, HasContributed(cross(cur), id, alice), "late contribution counts")
	checkEqInt(t, GetCurrentPot(cross(cur), id), contribution, "pot after late contribution")
}

// ---------------------------------------------------------------------------
// Aborts / access control
// ---------------------------------------------------------------------------

func TestAbortDoubleContribution(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur)
	contributeAs(cur, id, alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: contribution}})
	expectAbort(t, "already contributed this round", func() { Contribute(cross(cur), id) })
}

func TestAbortContributeWrongAmount(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur)
	// Too little.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: contribution - 1}})
	expectAbort(t, "must send exactly the contribution in ugnot", func() { Contribute(cross(cur), id) })
	// Nothing sent at all.
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 0}})
	expectAbort(t, "must send exactly the contribution in ugnot", func() { Contribute(cross(cur), id) })
	// Too much.
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: contribution + 5}})
	expectAbort(t, "must send exactly the contribution in ugnot", func() { Contribute(cross(cur), id) })
}

func TestAbortNonMemberContribute(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur)
	testing.SetRealm(testing.NewUserRealm(dave))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: contribution}})
	expectAbort(t, "not a member", func() { Contribute(cross(cur), id) })
}

func TestAbortContributeBeforeStart(cur realm, t *testing.T) {
	resetTestState()
	id := createCircleAs(cur, alice, "Belum", contribution, 3, roundDuration)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: contribution}})
	expectAbort(t, "circle is not active", func() { Contribute(cross(cur), id) })
}

func TestAbortAdvanceTooEarly(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur)
	contributeAs(cur, id, alice)
	// Only 1 of 3 contributed and the deadline has not passed.
	expectAbort(t, "round is not ready", func() { AdvanceRound(cross(cur), id) })
}

func TestAbortJoinAfterStart(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur) // already Active
	testing.SetRealm(testing.NewUserRealm(dave))
	expectAbort(t, "circle is not open", func() { Join(cross(cur), id) })
}

func TestAbortJoinTwice(cur realm, t *testing.T) {
	resetTestState()
	id := createCircleAs(cur, alice, "Ganda", contribution, 3, roundDuration)
	joinAs(cur, id, bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, "already a member", func() { Join(cross(cur), id) })
}

func TestAbortStartWithOneMember(cur realm, t *testing.T) {
	resetTestState()
	id := createCircleAs(cur, alice, "Sendiri", contribution, 3, roundDuration)
	testing.SetRealm(testing.NewUserRealm(alice))
	expectAbort(t, "need at least 2 members", func() { Start(cross(cur), id) })
}

func TestAbortStartByNonCreator(cur realm, t *testing.T) {
	resetTestState()
	id := createCircleAs(cur, alice, "Bukan", contribution, 3, roundDuration)
	joinAs(cur, id, bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, "only the creator can start", func() { Start(cross(cur), id) })
}

func TestAbortContributeAfterFinished(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur)
	for r := 0; r < 3; r++ {
		contributeAs(cur, id, alice)
		contributeAs(cur, id, bob)
		contributeAs(cur, id, carol)
		AdvanceRound(cross(cur), id)
	}
	checkEqStr(t, GetStatus(cross(cur), id), "Finished", "status finished")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: contribution}})
	expectAbort(t, "circle is not active", func() { Contribute(cross(cur), id) })
}

func TestAbortInvalidParams(cur realm, t *testing.T) {
	resetTestState()
	testing.SetRealm(testing.NewUserRealm(alice))
	expectAbort(t, "contribution must be positive", func() { CreateCircle(cross(cur), "Nol", 0, 3, roundDuration) })
	expectAbort(t, "maxMembers must be between 2 and 20", func() { CreateCircle(cross(cur), "Satu", contribution, 1, roundDuration) })
	expectAbort(t, "maxMembers must be between 2 and 20", func() { CreateCircle(cross(cur), "Banyak", contribution, 21, roundDuration) })
	expectAbort(t, "roundDuration must be at least 60s", func() { CreateCircle(cross(cur), "Cepat", contribution, 3, 30*time.Second) })
}

// ---------------------------------------------------------------------------
// Cancel
// ---------------------------------------------------------------------------

func TestCancelBeforeStart(cur realm, t *testing.T) {
	resetTestState()
	id := createCircleAs(cur, alice, "Batal", contribution, 3, roundDuration)
	joinAs(cur, id, bob)
	cancelAs(cur, id, alice)
	checkEqStr(t, GetStatus(cross(cur), id), "Cancelled", "status cancelled")
	testing.SetRealm(testing.NewUserRealm(carol))
	expectAbort(t, "circle is not open", func() { Join(cross(cur), id) })
}

func TestAbortCancelAfterStart(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	expectAbort(t, "circle is not open", func() { Cancel(cross(cur), id) })
}

func TestAbortCancelByNonCreator(cur realm, t *testing.T) {
	resetTestState()
	id := createCircleAs(cur, alice, "Batal2", contribution, 3, roundDuration)
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, "only the creator can cancel", func() { Cancel(cross(cur), id) })
}

// ---------------------------------------------------------------------------
// Registry / views
// ---------------------------------------------------------------------------

func TestRegistryTracksCircles(cur realm, t *testing.T) {
	resetTestState()
	checkEqInt(t, int64(CircleCount(cross(cur))), 0, "no circles at start")
	id1 := createCircleAs(cur, alice, "Satu", contribution, 3, roundDuration)
	id2 := createCircleAs(cur, bob, "Dua", contribution, 2, roundDuration)
	checkEqInt(t, int64(CircleCount(cross(cur))), 2, "two circles")
	ids := CircleIDs(cross(cur))
	checkEqInt(t, int64(len(ids)), 2, "two ids")
	checkEqInt(t, int64(ids[0]), int64(id1), "first id")
	checkEqInt(t, int64(ids[1]), int64(id2), "second id")
	c := GetCircle(cross(cur), id1)
	checkEqStr(t, c.Name, "Satu", "circle name")
	checkEqAddr(t, c.Creator, alice, "circle creator")
}

func TestMemberStatusViews(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur)
	checkTrue(t, IsMember(cross(cur), id, bob), "bob is a member")
	members := GetMembers(cross(cur), id)
	checkEqAddr(t, members[1], bob, "bob is member #1")
	checkEqInt(t, int64(GetMissedRounds(cross(cur), id, bob)), 0, "bob missed 0")
	checkTrue(t, !HasContributed(cross(cur), id, bob), "bob has not contributed yet")
	contributeAs(cur, id, bob)
	checkTrue(t, HasContributed(cross(cur), id, bob), "bob contributed")
	checkTrue(t, !IsMember(cross(cur), id, dave), "dave is not a member")
}

func TestAdvanceByNonMemberIsAllowed(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur)
	contributeAs(cur, id, alice)
	contributeAs(cur, id, bob)
	contributeAs(cur, id, carol)
	// Dave is not a member, but anyone may settle a ready round.
	advance(cur, id)
	checkEqAddr(t, GetRoundRecipient(cross(cur), id, 1), alice, "round 1 recipient")
}

func TestDeadlineAdvanceWithPartialContributions(cur realm, t *testing.T) {
	resetTestState()
	id := threeMemberCircle(cur)
	contributeAs(cur, id, alice)
	contributeAs(cur, id, bob)
	// carol misses round 1; deadline passes; alice (scheduled, contributed) gets 20.
	passDeadline()
	AdvanceRound(cross(cur), id)
	checkEqAddr(t, GetRoundRecipient(cross(cur), id, 1), alice, "round 1 recipient")
	checkEqInt(t, GetRoundPayout(cross(cur), id, 1), 20, "round 1 payout")
	checkEqInt(t, int64(GetMissedRounds(cross(cur), id, carol)), 1, "carol missed 1")
	checkEqInt(t, GetCurrentPot(cross(cur), id), 0, "pot drained")
}

// ---------------------------------------------------------------------------
// Render
// ---------------------------------------------------------------------------

func TestRender(cur realm, t *testing.T) {
	resetTestState()
	checkTrue(t, strings.Contains(Render(""), "No circles yet"), "empty home render")
	id := threeMemberCircle(cur)
	home := Render("")
	checkTrue(t, strings.Contains(home, "Arisan Keluarga"), "home lists the circle")
	checkTrue(t, strings.Contains(home, "Active"), "home shows status")
	detail := Render("1")
	checkTrue(t, strings.Contains(detail, "Arisan Keluarga"), "detail shows name")
	checkTrue(t, strings.Contains(detail, alice.String()), "detail shows alice")
	checkTrue(t, strings.Contains(detail, "0.00001 GNOT"), "detail shows contribution as GNOT")
	_ = id
	checkTrue(t, strings.Contains(Render("999"), "404"), "unknown circle renders 404")
}
