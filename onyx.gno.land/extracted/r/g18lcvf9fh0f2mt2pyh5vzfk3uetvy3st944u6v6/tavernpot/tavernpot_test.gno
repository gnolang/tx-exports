// Tests for Tavern Pot (arisan / rotating savings circle).
//
// The tests drive the public crossing functions exactly like a real user
// would: SetRealm(NewUserRealm(...)) selects the caller, SetOriginSend
// attaches the coins, SkipHeights moves the chain past round deadlines.
// No external gno.land test helpers are used, so the suite runs with a
// plain `gno test` and a GNOROOT checkout.
package tavernpot

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"
)

const (
	testContribution = int64(1000) // ugnot
	testDeposit      = int64(1000) // ugnot
	testRoundLen     = int64(100)
	testMaxMembers   = 4
)

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func taddr(name string) address {
	return chain.PackageAddress("gno.land/r/g18lcvf9fh0f2mt2pyh5vzfk3uetvy3st944u6v6/tavernpot/test/" + name)
}

func realmAddr() address {
	return chain.PackageAddress("gno.land/r/g18lcvf9fh0f2mt2pyh5vzfk3uetvy3st944u6v6/tavernpot")
}

func resetTestState() {
	circles = nil
	nextCircleID = 1
}

func send(amount int64) {
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: amount}})
}

func clearSend() {
	testing.SetOriginSend(chain.Coins{})
}

func fundRealm(amount int64) {
	testing.IssueCoins(realmAddr(), chain.Coins{{Denom: denom, Amount: amount}})
}

func bal(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, denom)
}

func check(t *testing.T, cond bool, msg string) {
	if !cond {
		t.Fatal(msg)
	}
}

func checkEqInt(t *testing.T, want, got int64, msg string) {
	if want != got {
		t.Fatalf("%s: want %d, got %d", msg, want, got)
	}
}

func checkEqStr(t *testing.T, want, got, msg string) {
	if want != got {
		t.Fatalf("%s: want %q, got %q", msg, want, got)
	}
}

// mustPanicMsg asserts that calling fn aborts with a message containing
// substr. It uses revive() — the same mechanism as
// gno.land/p/nt/uassert/v0 — so the realm-function call inside fn keeps
// the correct caller identity (cur.Previous().IsUserCall()).
func mustPanicMsg(t *testing.T, rlm realm, substr string, fn func(realm)) {
	r := revive(func() { fn(cross(rlm)) })
	if r == nil {
		t.Fatal("expected panic, but call succeeded")
	}
	msg, ok := r.(string)
	if !ok {
		t.Fatal("expected a string panic message")
	}
	if !strings.Contains(msg, substr) {
		t.Fatalf("expected panic containing %q, got %q", substr, msg)
	}
}

// setupCircle creates a 4-member circle (alice=creator, bob, carol, dave)
// with the standard test parameters and funds the realm. Returns the id.
func setupCircle(cur realm, t *testing.T) int {
	resetTestState()
	fundRealm(1000000000)
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	send(testDeposit)
	id := CreateCircle(cross(cur), "Warung Kopi", testContribution, testDeposit, testRoundLen, testMaxMembers)
	clearSend()
	for _, name := range []string{"bob", "carol", "dave"} {
		testing.SetRealm(testing.NewUserRealm(taddr(name)))
		send(testDeposit)
		JoinCircle(cross(cur), id)
		clearSend()
	}
	c := mustGetCircle(id)
	checkEqStr(t, statusActive, c.Status, "circle should be active once full")
	check(t, c.CurrentRound == 1, "round should start at 1")
	return id
}

func contributeAll(cur realm, id int, members []string) {
	for _, name := range members {
		testing.SetRealm(testing.NewUserRealm(taddr(name)))
		send(testContribution)
		Contribute(cross(cur), id)
		clearSend()
	}
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

func TestCreateAndJoin(cur realm, t *testing.T) {
	resetTestState()
	fundRealm(1000000000)

	// Bad parameters are rejected.
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	send(testDeposit)
	mustPanicMsg(t, cur, "name must be", func(cur realm) {
		CreateCircle(cur, "", testContribution, testDeposit, testRoundLen, testMaxMembers)
	})
	mustPanicMsg(t, cur, "contribution too small", func(cur realm) {
		CreateCircle(cur, "X", 10, testDeposit, testRoundLen, testMaxMembers)
	})
	mustPanicMsg(t, cur, "deposit must be", func(cur realm) {
		CreateCircle(cur, "X", testContribution, 500, testRoundLen, testMaxMembers)
	})
	mustPanicMsg(t, cur, "circle size", func(cur realm) {
		CreateCircle(cur, "X", testContribution, testDeposit, testRoundLen, 1)
	})
	clearSend()
	mustPanicMsg(t, cur, "must send exactly", func(cur realm) {
		CreateCircle(cur, "X", testContribution, testDeposit, testRoundLen, testMaxMembers)
	})
	clearSend()

	// Happy path: creator + 3 joins -> active.
	send(testDeposit)
	id := CreateCircle(cross(cur), "Warung Kopi", testContribution, testDeposit, testRoundLen, testMaxMembers)
	clearSend()
	check(t, id == 1, "first circle id should be 1")
	c := mustGetCircle(id)
	checkEqStr(t, statusForming, c.Status, "circle should be forming")
	check(t, len(c.Members) == 1, "creator should be the only member")

	// Duplicate join and wrong deposit rejected.
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	send(testDeposit)
	mustPanicMsg(t, cur, "already a member", func(cur realm) { JoinCircle(cur, id) })
	testing.SetRealm(testing.NewUserRealm(taddr("bob")))
	send(999)
	mustPanicMsg(t, cur, "must send exactly", func(cur realm) { JoinCircle(cur, id) })
	clearSend()

	for _, name := range []string{"bob", "carol", "dave"} {
		testing.SetRealm(testing.NewUserRealm(taddr(name)))
		send(testDeposit)
		JoinCircle(cross(cur), id)
		clearSend()
	}
	checkEqStr(t, statusActive, c.Status, "circle should activate when full")
	check(t, c.CurrentRound == 1, "round 1 should start on activation")

	// Joining a full/active circle is rejected.
	testing.SetRealm(testing.NewUserRealm(taddr("erin")))
	send(testDeposit)
	mustPanicMsg(t, cur, "not forming", func(cur realm) { JoinCircle(cur, id) })
	clearSend()
}

func TestFullCycle(cur realm, t *testing.T) {
	id := setupCircle(cur, t)
	members := []string{"alice", "bob", "carol", "dave"}
	order := []string{"alice", "bob", "carol", "dave"} // payout order == join order

	for round := 1; round <= 4; round++ {
		contributeAll(cur, id, members)
		recipient := taddr(order[round-1])
		before := bal(recipient)
		testing.SetRealm(testing.NewUserRealm(recipient))
		ClaimPot(cross(cur), id)
		checkEqInt(t, int64(4000), bal(recipient)-before, "pot should be 4 x contribution")
	}
	c := mustGetCircle(id)
	checkEqStr(t, statusFinished, c.Status, "circle should finish after every member took the pot")
	check(t, c.PotsPaid == 4, "4 pots should have been paid")
	checkEqInt(t, 16000, c.TotalPaidOut, "total paid out")

	// Everyone withdraws their deposit back.
	for _, name := range members {
		m := taddr(name)
		before := bal(m)
		testing.SetRealm(testing.NewUserRealm(m))
		WithdrawDeposit(cross(cur), id)
		checkEqInt(t, testDeposit, bal(m)-before, "deposit should be refunded in full")
		// Second withdrawal is rejected.
		mustPanicMsg(t, cur, "nothing to withdraw", func(cur realm) { WithdrawDeposit(cur, id) })
	}
}

func TestContributeGuards(cur realm, t *testing.T) {
	id := setupCircle(cur, t)

	// Wrong amount.
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	send(999)
	mustPanicMsg(t, cur, "must send exactly", func(cur realm) { Contribute(cur, id) })
	clearSend()

	// Non-member cannot contribute.
	testing.SetRealm(testing.NewUserRealm(taddr("erin")))
	send(testContribution)
	mustPanicMsg(t, cur, "not an active member", func(cur realm) { Contribute(cur, id) })
	clearSend()

	// Double contribution in the same round.
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	send(testContribution)
	Contribute(cross(cur), id)
	clearSend()
	send(testContribution)
	mustPanicMsg(t, cur, "already contributed", func(cur realm) { Contribute(cur, id) })
	clearSend()

	// Only the round recipient can claim.
	testing.SetRealm(testing.NewUserRealm(taddr("bob")))
	mustPanicMsg(t, cur, "only the round recipient", func(cur realm) { ClaimPot(cur, id) })

	// Recipient cannot claim before everyone settled.
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	mustPanicMsg(t, cur, "not fully settled", func(cur realm) { ClaimPot(cur, id) })
}

func TestDefaultPenalty(cur realm, t *testing.T) {
	id := setupCircle(cur, t)

	// Round 1: dave does not contribute.
	contributeAll(cur, id, []string{"alice", "bob", "carol"})

	// Penalizing before the deadline is rejected.
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	mustPanicMsg(t, cur, "deadline has not passed", func(cur realm) { Penalize(cur, id, taddr("dave")) })

	// Move past the deadline and penalize dave (anyone may do it).
	testing.SkipHeights(testRoundLen + 1)
	testing.SetRealm(testing.NewUserRealm(taddr("bob")))
	Penalize(cross(cur), id, taddr("dave"))

	c := mustGetCircle(id)
	daveIdx := memberIndex(c, taddr("dave"))
	check(t, !c.Active[daveIdx], "dave should be expelled after one default with 1x deposit")
	checkEqInt(t, 0, c.Deposits[daveIdx], "dave's deposit should be fully seized")
	check(t, c.Defaults[daveIdx] == 1, "dave should have 1 default")
	check(t, c.PaidThisRound[daveIdx], "dave should count as settled for the round")

	// The round still completes and the recipient gets the FULL pot:
	// 3 contributions + dave's seized deposit = 4 x contribution.
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	before := bal(taddr("alice"))
	ClaimPot(cross(cur), id)
	checkEqInt(t, 4000, bal(taddr("alice"))-before, "pot should be 4 x contribution after expulsion (seized deposit covers dave)")

	// Dave can never take a pot: rounds 2 and 3 go to bob and carol.
	contributeAll(cur, id, []string{"alice", "bob", "carol"})
	testing.SetRealm(testing.NewUserRealm(taddr("bob")))
	ClaimPot(cross(cur), id)
	contributeAll(cur, id, []string{"alice", "bob", "carol"})
	testing.SetRealm(testing.NewUserRealm(taddr("carol")))
	ClaimPot(cross(cur), id)

	checkEqStr(t, statusFinished, c.Status, "circle should finish once all active members took the pot")
	check(t, c.PotsPaid == 3, "3 pots should have been paid")

	// Dave gets nothing back: no pot, no deposit.
	testing.SetRealm(testing.NewUserRealm(taddr("dave")))
	mustPanicMsg(t, cur, "nothing to withdraw", func(cur realm) { WithdrawDeposit(cur, id) })
	checkEqInt(t, 0, bal(taddr("dave")), "dave should end with zero balance")

	// The surviving members get their deposits back.
	for _, name := range []string{"alice", "bob", "carol"} {
		testing.SetRealm(testing.NewUserRealm(taddr(name)))
		WithdrawDeposit(cross(cur), id)
	}
}

func TestTopUpSecondChance(cur realm, t *testing.T) {
	resetTestState()
	fundRealm(1000000000)
	deposit := int64(2000) // 2x contribution: one default is survivable

	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	send(deposit)
	id := CreateCircle(cross(cur), "Second Chance", testContribution, deposit, testRoundLen, testMaxMembers)
	clearSend()
	for _, name := range []string{"bob", "carol", "dave"} {
		testing.SetRealm(testing.NewUserRealm(taddr(name)))
		send(deposit)
		JoinCircle(cross(cur), id)
		clearSend()
	}

	// Round 1: dave defaults, is penalized, keeps 1000 deposit, stays in.
	contributeAll(cur, id, []string{"alice", "bob", "carol"})
	testing.SkipHeights(testRoundLen + 1)
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	Penalize(cross(cur), id, taddr("dave"))
	c := mustGetCircle(id)
	daveIdx := memberIndex(c, taddr("dave"))
	check(t, c.Active[daveIdx], "dave should survive one default with 2x deposit")
	checkEqInt(t, 1000, c.Deposits[daveIdx], "dave should have 1000 deposit left")

	// Dave tops his deposit back up to 2000.
	testing.SetRealm(testing.NewUserRealm(taddr("dave")))
	send(1000)
	TopUpDeposit(cross(cur), id)
	clearSend()
	checkEqInt(t, 2000, c.Deposits[daveIdx], "top-up should restore the deposit")

	// Round 1 completes, rounds 2-4 run cleanly.
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	ClaimPot(cross(cur), id)
	members := []string{"alice", "bob", "carol", "dave"}
	for _, recipient := range []string{"bob", "carol", "dave"} {
		contributeAll(cur, id, members)
		testing.SetRealm(testing.NewUserRealm(taddr(recipient)))
		ClaimPot(cross(cur), id)
	}
	checkEqStr(t, statusFinished, c.Status, "circle should finish")
	// Dave still takes his pot in round 4 and gets his deposit back.
	checkEqInt(t, 4000, bal(taddr("dave")), "dave should have received his 4000 pot")
	testing.SetRealm(testing.NewUserRealm(taddr("dave")))
	WithdrawDeposit(cross(cur), id)
	checkEqInt(t, 6000, bal(taddr("dave")), "dave should get his 2000 deposit back on top")
}

func TestLeaveAndCancel(cur realm, t *testing.T) {
	resetTestState()
	fundRealm(1000000000)

	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	send(testDeposit)
	id := CreateCircle(cross(cur), "Fragile", testContribution, testDeposit, testRoundLen, testMaxMembers)
	clearSend()

	// Bob joins, then leaves and gets his deposit back.
	testing.SetRealm(testing.NewUserRealm(taddr("bob")))
	send(testDeposit)
	JoinCircle(cross(cur), id)
	clearSend()
	before := bal(taddr("bob"))
	testing.SetRealm(testing.NewUserRealm(taddr("bob")))
	LeaveCircle(cross(cur), id)
	checkEqInt(t, testDeposit, bal(taddr("bob"))-before, "leaving should refund the deposit")
	c := mustGetCircle(id)
	check(t, len(c.Members) == 1, "bob should be removed from the circle")

	// The creator cannot leave, only cancel.
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	mustPanicMsg(t, cur, "creator must cancel", func(cur realm) { LeaveCircle(cur, id) })

	// A non-creator cannot cancel.
	testing.SetRealm(testing.NewUserRealm(taddr("carol")))
	send(testDeposit)
	JoinCircle(cross(cur), id)
	clearSend()
	mustPanicMsg(t, cur, "only the creator", func(cur realm) { CancelCircle(cur, id) })

	// Creator cancels: everyone is refunded.
	aliceBefore := bal(taddr("alice"))
	carolBefore := bal(taddr("carol"))
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	CancelCircle(cross(cur), id)
	checkEqInt(t, testDeposit, bal(taddr("alice"))-aliceBefore, "cancel should refund the creator")
	checkEqInt(t, testDeposit, bal(taddr("carol"))-carolBefore, "cancel should refund members")
	checkEqStr(t, statusCancelled, c.Status, "circle should be cancelled")

	// No further action is possible on a cancelled circle.
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	mustPanicMsg(t, cur, "not active", func(cur realm) { Contribute(cur, id) })
}

func TestWithdrawLockedWhileActive(cur realm, t *testing.T) {
	id := setupCircle(cur, t)
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	mustPanicMsg(t, cur, "locked until the circle finishes", func(cur realm) { WithdrawDeposit(cur, id) })
}

func TestPenalizeGuards(cur realm, t *testing.T) {
	id := setupCircle(cur, t)

	// Penalizing a non-member is rejected (after the deadline).
	testing.SkipHeights(testRoundLen + 1)
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	mustPanicMsg(t, cur, "not an active member", func(cur realm) { Penalize(cur, id, taddr("erin")) })

	// Penalizing a member who already settled this round is rejected.
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	send(testContribution)
	Contribute(cross(cur), id)
	clearSend()
	mustPanicMsg(t, cur, "already settled", func(cur realm) { Penalize(cur, id, taddr("alice")) })

	// Penalizing a member who defaulted works once, then they are expelled
	// and no longer active — a second penalty is rejected as non-active.
	testing.SetRealm(testing.NewUserRealm(taddr("bob")))
	Penalize(cross(cur), id, taddr("dave"))
	mustPanicMsg(t, cur, "not an active member", func(cur realm) { Penalize(cur, id, taddr("dave")) })
}

func TestDoubleClaimAndPostFinish(cur realm, t *testing.T) {
	id := setupCircle(cur, t)
	members := []string{"alice", "bob", "carol", "dave"}

	// A claim cannot be repeated in the same round: after round 1 is
	// claimed, the next recipient is bob, not alice.
	contributeAll(cur, id, members)
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	ClaimPot(cross(cur), id)
	mustPanicMsg(t, cur, "only the round recipient", func(cur realm) { ClaimPot(cur, id) })

	// Run the remaining rounds to finish the circle.
	for _, recipient := range []string{"bob", "carol", "dave"} {
		contributeAll(cur, id, members)
		testing.SetRealm(testing.NewUserRealm(taddr(recipient)))
		ClaimPot(cross(cur), id)
	}
	c := mustGetCircle(id)
	checkEqStr(t, statusFinished, c.Status, "circle should be finished")

	// Every state-changing call is rejected on a finished circle.
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	send(testContribution)
	mustPanicMsg(t, cur, "not active", func(cur realm) { Contribute(cur, id) })
	clearSend()
	mustPanicMsg(t, cur, "not active", func(cur realm) { ClaimPot(cur, id) })
	mustPanicMsg(t, cur, "not active", func(cur realm) { Penalize(cur, id, taddr("bob")) })
	send(testDeposit)
	mustPanicMsg(t, cur, "closed", func(cur realm) { TopUpDeposit(cur, id) })
	clearSend()
}

func TestTopUpGuards(cur realm, t *testing.T) {
	id := setupCircle(cur, t)

	// Top-up with no coins attached is rejected.
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	clearSend()
	mustPanicMsg(t, cur, "must send ugnot", func(cur realm) { TopUpDeposit(cur, id) })

	// A non-member cannot top up.
	testing.SetRealm(testing.NewUserRealm(taddr("erin")))
	send(1000)
	mustPanicMsg(t, cur, "not an active member", func(cur realm) { TopUpDeposit(cur, id) })
	clearSend()

	// An expelled member cannot top up.
	contributeAll(cur, id, []string{"alice", "bob", "carol"})
	testing.SkipHeights(testRoundLen + 1)
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	Penalize(cross(cur), id, taddr("dave"))
	testing.SetRealm(testing.NewUserRealm(taddr("dave")))
	send(1000)
	mustPanicMsg(t, cur, "not an active member", func(cur realm) { TopUpDeposit(cur, id) })
	clearSend()
}

func TestViewHelpers(cur realm, t *testing.T) {
	id := setupCircle(cur, t)

	// CircleCount / GetCircle.
	check(t, CircleCount() == 1, "one circle should exist")
	check(t, GetCircle(id) != nil, "GetCircle should find the circle")
	check(t, GetCircle(999) == nil, "GetCircle should return nil for unknown id")

	// Pot and recipient views while active.
	checkEqInt(t, 4000, PotAmount(id), "pot should be 4 x contribution")
	recipient, ok := CurrentRecipient(id)
	check(t, ok && recipient == taddr("alice"), "round 1 recipient should be alice")
	check(t, RoundDeadline(id) > 0, "round deadline should be set while active")
	left := BlocksRemaining(id)
	check(t, left > 0 && left <= testRoundLen, "blocks remaining should be within the round length")

	// A second circle gets the next id and does not disturb the first.
	testing.SetRealm(testing.NewUserRealm(taddr("erin")))
	send(testDeposit)
	id2 := CreateCircle(cross(cur), "Second Pot", testContribution, testDeposit, testRoundLen, 2)
	clearSend()
	check(t, id2 == id+1, "second circle id should follow the first")
	check(t, CircleCount() == 2, "two circles should exist")
	checkEqInt(t, 0, PotAmount(id2), "a forming circle has no pot yet")
	checkEqInt(t, 0, RoundDeadline(id2), "a forming circle has no deadline yet")
	checkEqInt(t, 0, BlocksRemaining(id2), "a forming circle has no blocks remaining")

	// After the deadline passes, BlocksRemaining clamps to 0.
	testing.SkipHeights(testRoundLen + 1)
	checkEqInt(t, 0, BlocksRemaining(id), "blocks remaining should clamp to 0 past the deadline")
}

func TestRender(cur realm, t *testing.T) {
	id := setupCircle(cur, t)
	home := Render("")
	check(t, strings.Contains(home, "Tavern Pot"), "home should mention Tavern Pot")
	check(t, strings.Contains(home, "Warung Kopi"), "home should list the circle")
	check(t, strings.Contains(home, "forming") || strings.Contains(home, "active"), "home should show status")

	detail := Render(strconv.Itoa(id))
	check(t, strings.Contains(detail, "Warung Kopi"), "detail should show the name")
	check(t, strings.Contains(detail, "1000 ugnot"), "detail should show the contribution")
	check(t, strings.Contains(detail, taddr("alice").String()), "detail should list members")
	check(t, strings.Contains(detail, "Next to take the pot"), "detail should show the next recipient")
	check(t, strings.Contains(detail, "blocks left"), "detail should show the deadline countdown")
	check(t, strings.Contains(home, "4000 ugnot"), "home should show the pot of an active circle")

	missing := Render("999")
	check(t, strings.Contains(missing, "No circle"), "unknown id should render a notice")
}

// ---------------------------------------------------------------------------
// Audit PoC tests (skill-application audit, 7 Des 2026). Each test asserts
// the FIXED behavior, so it FAILS on the pre-fix code (red) and PASSES
// after the fix (green).
// ---------------------------------------------------------------------------

// AUDIT-1 (accounting desync): a penalized member's seized deposit must
// cover their missing contribution, so the round recipient still gets the
// FULL pot (see the realm header comment: "the recipient still gets a full
// pot"). Pre-fix the pot shrinks to 3x and the seized 1000 ugnot is locked
// in the realm forever with no liability backing it.
func TestAuditExpelledPotCoversDefault(cur realm, t *testing.T) {
	id := setupCircle(cur, t)

	// Round 1: dave defaults; penalize + expel him after the deadline.
	contributeAll(cur, id, []string{"alice", "bob", "carol"})
	testing.SkipHeights(testRoundLen + 1)
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	Penalize(cross(cur), id, taddr("dave"))

	// Alice claims: full pot of 4 x contribution (3 paid + 1 covered by
	// dave's seized deposit), not the shrunken 3 x pot.
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	before := bal(taddr("alice"))
	ClaimPot(cross(cur), id)
	checkEqInt(t, 4000, bal(taddr("alice"))-before, "pot should be 4 x contribution: seized deposit covers the default")

	// Rounds 2-3 go to bob and carol (3 x contribution each).
	contributeAll(cur, id, []string{"alice", "bob", "carol"})
	testing.SetRealm(testing.NewUserRealm(taddr("bob")))
	ClaimPot(cross(cur), id)
	contributeAll(cur, id, []string{"alice", "bob", "carol"})
	testing.SetRealm(testing.NewUserRealm(taddr("carol")))
	ClaimPot(cross(cur), id)

	// Everyone withdraws their deposit back.
	for _, name := range []string{"alice", "bob", "carol"} {
		testing.SetRealm(testing.NewUserRealm(taddr(name)))
		WithdrawDeposit(cross(cur), id)
	}

	// Final receipts: alice 4000 pot + 1000 deposit; bob/carol 3000 + 1000.
	checkEqInt(t, 5000, bal(taddr("alice")), "alice should have received full pot + deposit")
	checkEqInt(t, 4000, bal(taddr("bob")), "bob should have received pot + deposit")
	checkEqInt(t, 4000, bal(taddr("carol")), "carol should have received pot + deposit")
	checkEqInt(t, 0, bal(taddr("dave")), "dave should end with zero balance")
}

// AUDIT-2 (stranded round funds): when the LAST recipient defaults in the
// final round, Penalize finishes the circle — but the honest members'
// contributions for that round were already paid in and no pot is ever
// paid. Pre-fix those funds (3000 ugnot in a 4-member circle) are locked
// in the realm forever. They must be refunded to the contributors.
func TestAuditFinalRoundDefaultRefunds(cur realm, t *testing.T) {
	id := setupCircle(cur, t)
	members := []string{"alice", "bob", "carol", "dave"}

	// Rounds 1-3 run cleanly to alice, bob, carol.
	for _, recipient := range []string{"alice", "bob", "carol"} {
		contributeAll(cur, id, members)
		testing.SetRealm(testing.NewUserRealm(taddr(recipient)))
		ClaimPot(cross(cur), id)
	}
	// Round 4 (dave's turn): alice, bob, carol contribute; dave defaults.
	contributeAll(cur, id, []string{"alice", "bob", "carol"})
	testing.SkipHeights(testRoundLen + 1)
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	Penalize(cross(cur), id, taddr("dave"))
	c := mustGetCircle(id)
	checkEqStr(t, statusFinished, c.Status, "circle should finish once the last recipient is expelled")

	// Each honest member gets their round-4 contribution refunded.
	checkEqInt(t, 5000, bal(taddr("alice")), "alice: 4000 pot + 1000 round-4 refund")
	checkEqInt(t, 5000, bal(taddr("bob")), "bob: 4000 pot + 1000 round-4 refund")
	checkEqInt(t, 5000, bal(taddr("carol")), "carol: 4000 pot + 1000 round-4 refund")
	checkEqInt(t, 0, bal(taddr("dave")), "dave should end with zero balance")
}

// AUDIT-3 (exported pointer to mutable state — official Gno review guide
// #3): GetCircle returns a pointer to the stored Circle. Mutating the
// returned value must NOT change realm state.
func TestAuditGetCircleReturnsCopy(cur realm, t *testing.T) {
	id := setupCircle(cur, t)
	got := GetCircle(id)
	check(t, got != nil, "GetCircle should find the circle")
	got.Deposits[0] = 999999
	got.Received[0] = true
	got.Members[0] = taddr("erin")
	stored := mustGetCircle(id)
	checkEqInt(t, testDeposit, stored.Deposits[0], "mutating the returned copy must not change the stored deposit")
	check(t, !stored.Received[0], "mutating the returned copy must not change stored Received")
	check(t, stored.Members[0] == taddr("alice"), "mutating the returned copy must not change stored Members")
}

// AUDIT-4 (Render injection — official Gno review guide #10): a circle
// name is user input rendered raw into Markdown. A name containing a
// markdown link or a pipe must not inject a link or break the table.
func TestAuditRenderEscapesName(cur realm, t *testing.T) {
	resetTestState()
	fundRealm(1000000000)
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	send(testDeposit)
	id := CreateCircle(cross(cur), "A|B [x](https://evil.example)", testContribution, testDeposit, testRoundLen, testMaxMembers)
	clearSend()

	detail := Render(strconv.Itoa(id))
	check(t, !strings.Contains(detail, "[x](https://evil.example)"), "render must not emit the injected link raw")
	check(t, strings.Contains(detail, "A\\|B"), "render must escape the pipe in the name")

	// A name with a control character (newline) is rejected at creation.
	send(testDeposit)
	mustPanicMsg(t, cur, "name must be", func(cur realm) {
		CreateCircle(cur, "Bad\nName", testContribution, testDeposit, testRoundLen, testMaxMembers)
	})
	clearSend()
}

// AUDIT-5 (integer overflow defense): an absurd contribution must be
// rejected, so pot = members x contribution can never overflow int64.
func TestAuditContributionCap(cur realm, t *testing.T) {
	resetTestState()
	fundRealm(1000000000)
	testing.SetRealm(testing.NewUserRealm(taddr("alice")))
	send(testDeposit)
	mustPanicMsg(t, cur, "too large", func(cur realm) {
		CreateCircle(cur, "Huge", int64(1)<<62, testDeposit, testRoundLen, testMaxMembers)
	})
	clearSend()
}
