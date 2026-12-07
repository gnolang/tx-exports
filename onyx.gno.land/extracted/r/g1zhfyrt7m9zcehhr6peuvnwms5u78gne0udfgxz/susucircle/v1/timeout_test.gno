package susucircle

import (
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"

	susu "gno.land/p/g1zhfyrt7m9zcehhr6peuvnwms5u78gne0udfgxz/susucircle/v1"
)

// Test blocks are 5 seconds apart, so an hour-long round lasts 720 blocks.
const (
	blocksPerRound = testRoundMinutes * 60 / 5
	pastDeadline   = blocksPerRound + 1
)

func resolve(cur realm, by address, id uint64) {
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(by))
	ResolveRound(cross(cur), id)
}

func TestDeadlinesFollowRounds(cur realm, t *testing.T) {
	reset()
	id := fullCircle(cur, t)
	first, ok := Deadline(id)
	urequire.True(t, ok)
	uassert.True(t, first.Equal(time.Now().Add(testRoundMinutes*time.Minute)), "round 1 is due an hour after the circle fills")

	// Round 1 pays out half an hour in; round 2's clock starts then.
	testing.SkipHeights(blocksPerRound / 2)
	deposit(cur, ama, id)
	deposit(cur, kofi, id)
	deposit(cur, esi, id)
	second, ok := Deadline(id)
	urequire.True(t, ok)
	uassert.True(t, second.Equal(time.Now().Add(testRoundMinutes*time.Minute)), "round 2 is due an hour after round 1 paid out")
	uassert.True(t, second.After(first))

	// An open circle has no deadline yet.
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(yaw))
	open := CreateCircle(cross(cur), "Not started", 3, contribution, testRoundMinutes, false)
	_, ok = Deadline(open)
	uassert.False(t, ok)
}

// Paying late still counts, and a late payment that completes the round
// pays out as normal.
func TestLatePaymentStillCompletesRound(cur realm, t *testing.T) {
	reset()
	id := fullCircle(cur, t)
	deposit(cur, kofi, id)
	deposit(cur, esi, id)
	uassert.False(t, PaidLate(id, kofi))

	testing.SkipHeights(pastDeadline)
	start := balance(ama)
	deposit(cur, ama, id)

	uassert.Equal(t, start+susu.PotSize(3, contribution), balance(ama), "a late last payment still pays the pot")
	uassert.Equal(t, 1, PayoutsMade(id))
	_, status, _, _, round, _, _ := CircleInfo(id)
	uassert.Equal(t, "active", status)
	uassert.Equal(t, 2, round)

	score, onTime, late, defaulted, _ := Reliability(ama)
	uassert.Equal(t, 0, onTime)
	uassert.Equal(t, 1, late)
	uassert.Equal(t, 0, defaulted)
	uassert.Equal(t, 50, score)
	_, onTime, late, _, _ = Reliability(kofi)
	uassert.Equal(t, 1, onTime)
	uassert.Equal(t, 0, late)
}

func TestPaidLateIsVisibleUntilPayout(cur realm, t *testing.T) {
	reset()
	id := fullCircle(cur, t)
	deposit(cur, kofi, id)
	testing.SkipHeights(pastDeadline)
	deposit(cur, esi, id)
	uassert.False(t, PaidLate(id, kofi))
	uassert.True(t, PaidLate(id, esi))
	uassert.False(t, PaidLate(id, ama), "unpaid is not late-paid")
	uassert.False(t, PaidLate(id, yaw), "outsiders are never late")
}

// The heart of the design: after the deadline, the open round is refunded
// in full, non-payers are marked, finished rounds are left alone.
func TestResolveRefundsAndMarksDefaulters(cur realm, t *testing.T) {
	reset()
	id := newFullCircle(cur, t, contribution, ama, kofi, esi, yaw)
	// Round 1 completes: Ama collects.
	for _, m := range []address{ama, kofi, esi, yaw} {
		deposit(cur, m, id)
	}
	amaAfterRound1 := balance(ama)

	// Round 2 (Kofi collects): Kofi pays on time, Esi pays late, Yaw and
	// Ama never pay.
	deposit(cur, kofi, id)
	testing.SkipHeights(pastDeadline)
	deposit(cur, esi, id)
	uassert.Equal(t, 2*contribution, Held())

	kofiBefore, esiBefore := balance(kofi), balance(esi)
	resolve(cur, adjoa, id) // not even a member: anyone may resolve

	_, status, _, _, round, pot, _ := CircleInfo(id)
	uassert.Equal(t, "defaulted", status)
	uassert.Equal(t, 2, round, "the round that failed is kept for the record")
	uassert.Equal(t, int64(0), pot)
	uassert.Equal(t, int64(0), Held())
	uassert.Equal(t, kofiBefore+contribution, balance(kofi), "on-time payer refunded")
	uassert.Equal(t, esiBefore+contribution, balance(esi), "late payer refunded too")
	uassert.Equal(t, amaAfterRound1, balance(ama), "round 1's pot stays with Ama")
	uassert.Equal(t, 1, PayoutsMade(id))
	uassert.Equal(t, Held(), balance(realmAddr), "the realm keeps nothing it does not owe")

	failed, defaulters := Defaulters(id)
	uassert.Equal(t, 2, failed)
	assertMembers(t, defaulters, ama, yaw)

	tests := []struct {
		who                            address
		score, onTime, late, defaulted int
	}{
		{ama, 50, 1, 0, 1},   // paid round 1, skipped round 2
		{kofi, 100, 2, 0, 0}, // never missed
		{esi, 75, 1, 1, 0},   // one late payment
		{yaw, 50, 1, 0, 1},
		{adjoa, susu.NoScore, 0, 0, 0}, // resolving does not create a record
	}
	for _, tc := range tests {
		score, onTime, late, defaulted, _ := Reliability(tc.who)
		uassert.Equal(t, tc.score, score, tc.who.String())
		uassert.Equal(t, tc.onTime, onTime, tc.who.String())
		uassert.Equal(t, tc.late, late, tc.who.String())
		uassert.Equal(t, tc.defaulted, defaulted, tc.who.String())
	}

	// The circle is closed for good.
	withCoins(ugnot(contribution))
	testing.SetRealm(testing.NewUserRealm(ama))
	uassert.AbortsWithMessage(t, cur, susu.ErrNotActive.Error(), func() { Deposit(cross(cur), id) })
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(kofi))
	uassert.AbortsWithMessage(t, cur, susu.ErrNotActive.Error(), func() { ResolveRound(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(ama))
	uassert.AbortsWithMessage(t, cur, susu.ErrCannotCancel.Error(), func() { Cancel(cross(cur), id) })
	_, ok := NextRecipient(id)
	uassert.False(t, ok)
}

func TestResolveWhenNobodyPaid(cur realm, t *testing.T) {
	reset()
	id := fullCircle(cur, t)
	testing.SkipHeights(pastDeadline)
	resolve(cur, kofi, id)
	_, defaulters := Defaulters(id)
	assertMembers(t, defaulters, ama, kofi, esi)
	uassert.Equal(t, int64(0), Held())
	for _, m := range []address{ama, kofi, esi} {
		score, _, _, defaulted, started := Reliability(m)
		uassert.Equal(t, 0, score)
		uassert.Equal(t, 1, defaulted)
		uassert.Equal(t, 1, started)
	}
}

type resolveCase struct {
	name   string
	skip   int64
	opened bool // resolve an open circle instead of a running one
	payers []address
	send   bool
	want   string
}

func TestResolveRejections(cur realm, t *testing.T) {
	tests := []resolveCase{
		{"before the deadline", 10, false, []address{kofi}, false, susu.ErrNotOverdue.Error()},
		{"exactly at the deadline", blocksPerRound, false, []address{kofi}, false, susu.ErrNotOverdue.Error()},
		{"circle still open", pastDeadline, true, nil, false, susu.ErrNotActive.Error()},
		{"coins attached", pastDeadline, false, []address{kofi}, true, susu.ErrUnexpectedSend.Error()},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) { runResolveCase(cur, t, tc) })
	}
}

func runResolveCase(cur realm, t *testing.T, tc resolveCase) {
	reset()
	var id uint64
	if tc.opened {
		withoutCoins()
		testing.SetRealm(testing.NewUserRealm(ama))
		id = CreateCircle(cross(cur), "Open", 3, contribution, testRoundMinutes, false)
	} else {
		id = fullCircle(cur, t)
	}
	for _, p := range tc.payers {
		deposit(cur, p, id)
	}
	testing.SkipHeights(tc.skip)
	heldBefore := Held()
	if tc.send {
		withCoins(ugnot(1))
	} else {
		withoutCoins()
	}
	testing.SetRealm(testing.NewUserRealm(esi))
	uassert.AbortsWithMessage(t, cur, tc.want, func() { ResolveRound(cross(cur), id) })
	uassert.Equal(t, heldBefore, Held())
	_, status, _, _, _, _, _ := CircleInfo(id)
	uassert.NotEqual(t, "defaulted", status)
}

// A resolved circle in one place must not touch the coins of another.
func TestResolveLeavesOtherCirclesAlone(cur realm, t *testing.T) {
	reset()
	a := fullCircle(cur, t)
	b := newFullCircle(cur, t, 2*contribution, yaw, adjoa, kofi)
	deposit(cur, kofi, a)
	withCoins(ugnot(2 * contribution))
	testing.SetRealm(testing.NewUserRealm(adjoa))
	Deposit(cross(cur), b)
	uassert.Equal(t, 3*contribution, Held())

	testing.SkipHeights(pastDeadline)
	resolve(cur, esi, a)
	uassert.Equal(t, 2*contribution, Held(), "circle b's payment is still held")
	_, status, _, _, _, pot, _ := CircleInfo(b)
	uassert.Equal(t, "active", status)
	uassert.Equal(t, 2*contribution, pot)

	// b is overdue too, and can be resolved on its own.
	resolve(cur, esi, b)
	uassert.Equal(t, int64(0), Held())
}
