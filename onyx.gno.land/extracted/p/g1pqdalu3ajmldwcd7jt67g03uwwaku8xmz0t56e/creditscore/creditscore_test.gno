package creditscore

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestNewAddressDefaults(t *testing.T) {
	tr := NewTracker()
	alice := testutils.TestAddress("alice")

	p := tr.GetProfile(alice)
	uassert.Equal(t, alice, p.Address)
	uassert.Equal(t, int64(0), p.OnTimePayments)
	uassert.Equal(t, int64(0), p.LatePayments)
	uassert.Equal(t, int64(0), p.Slashes)
	uassert.Equal(t, int64(0), p.CompletedCircles)
	uassert.Equal(t, int64(0), p.Streak)

	uassert.Equal(t, BaseScore, tr.Score(alice))
	uassert.Equal(t, TierNew, tr.Tier(alice))
}

func TestTierProgression(t *testing.T) {
	tr := NewTracker()
	alice := testutils.TestAddress("alice")

	// 4 on-time payments: 300 + 4*25 + 4*10 = 440 -> Reliable
	for i := 0; i < 4; i++ {
		tr.RecordOnTime(alice)
	}
	uassert.Equal(t, int64(440), tr.Score(alice))
	uassert.Equal(t, TierReliable, tr.Tier(alice))

	// 6 more on-time (10 total, streak 10 -> +100) + 1 completed (+50): 300 + 250 + 100 + 50 = 700 -> Trusted
	for i := 0; i < 6; i++ {
		tr.RecordOnTime(alice)
	}
	tr.RecordCompletedCircle(alice)
	uassert.Equal(t, int64(700), tr.Score(alice))
	uassert.Equal(t, TierTrusted, tr.Tier(alice))

	// 6 more on-time (16 total, streak 16 capped at 100) + 2 more completed (3 total):
	// 300 + 400 + 100 + 150 = 950 -> Elder
	for i := 0; i < 6; i++ {
		tr.RecordOnTime(alice)
	}
	tr.RecordCompletedCircle(alice)
	tr.RecordCompletedCircle(alice)
	uassert.Equal(t, int64(950), tr.Score(alice))
	uassert.Equal(t, TierElder, tr.Tier(alice))
}

func TestLateAndSlashResetStreakAndClamp(t *testing.T) {
	tr := NewTracker()
	bob := testutils.TestAddress("bob")

	tr.RecordOnTime(bob)
	tr.RecordOnTime(bob)
	uassert.Equal(t, int64(2), tr.GetProfile(bob).Streak)

	// Late resets streak and deducts LatePenalty
	tr.RecordLate(bob)
	uassert.Equal(t, int64(0), tr.GetProfile(bob).Streak)
	uassert.Equal(t, int64(1), tr.GetProfile(bob).LatePayments)
	// 300 + 50 + 0 - 40 = 310
	uassert.Equal(t, int64(310), tr.Score(bob))

	// Multiple slashes clamp at MinScore (0)
	for i := 0; i < 5; i++ {
		tr.RecordSlash(bob)
	}
	uassert.Equal(t, int64(0), tr.Score(bob))
	uassert.Equal(t, TierNew, tr.Tier(bob))
}

func TestMaxScoreClampAndOverflowSafety(t *testing.T) {
	p := Profile{
		Address:          testutils.TestAddress("elder"),
		OnTimePayments:   1000000,
		CompletedCircles: 1000000,
		Streak:           1000000,
	}
	uassert.Equal(t, MaxScore, ComputeScore(p))
	uassert.Equal(t, TierElder, TierForScore(ComputeScore(p)))
}

func TestInvalidAddressPanicsOnWrite(t *testing.T) {
	tr := NewTracker()
	var zero address
	uassert.PanicsWithMessage(t, nil, "invalid address", func() {
		tr.RecordOnTime(zero)
	})
	uassert.Equal(t, int64(0), tr.GetProfile(zero).OnTimePayments)
}

func TestIterateDeterministicOrder(t *testing.T) {
	tr := NewTracker()
	a := testutils.TestAddress("alice")
	b := testutils.TestAddress("bob")
	tr.RecordOnTime(b)
	tr.RecordOnTime(a)

	count := 0
	var prev string
	tr.Iterate(func(p Profile) bool {
		if prev != "" && p.Address.String() <= prev {
			t.Fatalf("expected sorted order, got %s after %s", p.Address.String(), prev)
		}
		prev = p.Address.String()
		count++
		return false
	})
	uassert.Equal(t, 2, count)
}
