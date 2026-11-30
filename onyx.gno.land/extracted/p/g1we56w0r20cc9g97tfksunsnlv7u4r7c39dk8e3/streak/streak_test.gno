package streak

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func assertNoError(t *testing.T, err error) {
	if err != nil {
		uassert.True(t, false, "unexpected error: "+err.Error())
	}
}

func assertError(t *testing.T, err error, want string) {
	if err == nil {
		uassert.True(t, false, "expected error: "+want)
		return
	}
	uassert.Equal(t, want, err.Error())
}

func assertDays(t *testing.T, want []int64, got []int64) {
	uassert.Equal(t, len(want), len(got))
	for i := 0; i < len(want) && i < len(got); i++ {
		uassert.Equal(t, want[i], got[i])
	}
}

func TestDayIndex(t *testing.T) {
	uassert.Equal(t, int64(0), DayIndex(0))
	uassert.Equal(t, int64(0), DayIndex(secondsPerDay-1))
	uassert.Equal(t, int64(1), DayIndex(secondsPerDay))
	uassert.Equal(t, int64(-1), DayIndex(-1))
	uassert.Equal(t, int64(-1), DayIndex(-secondsPerDay))
	uassert.Equal(t, int64(-2), DayIndex(-secondsPerDay-1))
}

func TestNewTrackerAndCheckIn(t *testing.T) {
	start := int64(10) * secondsPerDay
	tr := NewTracker(start, 0)

	assertError(t, tr.CheckIn(start-secondsPerDay), "check-in before start")
	assertError(t, tr.CheckIn(start-1), "check-in before start")
	uassert.Equal(t, 0, tr.Total())

	assertNoError(t, tr.CheckIn(start+100))
	uassert.True(t, tr.HasCheckedIn(10))
	uassert.Equal(t, 1, tr.Total())

	assertError(t, tr.CheckIn(start+200), "duplicate check-in")

	assertNoError(t, tr.CheckIn(start+secondsPerDay))
	uassert.True(t, tr.HasCheckedIn(11))
	uassert.Equal(t, 2, tr.Total())
}

func TestCurrent(t *testing.T) {
	tr := NewTracker(0, 0)
	assertNoError(t, tr.CheckIn(0))
	assertNoError(t, tr.CheckIn(secondsPerDay))
	assertNoError(t, tr.CheckIn(2*secondsPerDay))

	uassert.Equal(t, 3, tr.Current(2*secondsPerDay+10))
	uassert.Equal(t, 3, tr.Current(3*secondsPerDay+10))
	uassert.Equal(t, 0, tr.Current(4*secondsPerDay+10))

	tr2 := NewTracker(0, 0)
	assertNoError(t, tr2.CheckIn(0))
	uassert.Equal(t, 1, tr2.Current(0))
	uassert.Equal(t, 1, tr2.Current(secondsPerDay+10))
	uassert.Equal(t, 0, tr2.Current(2*secondsPerDay+10))
}

func TestLongestRevokeTotal(t *testing.T) {
	tr := NewTracker(0, 0)
	days := []int64{0, 1, 2, 5, 6}
	for _, d := range days {
		assertNoError(t, tr.CheckIn(d*secondsPerDay))
	}

	uassert.Equal(t, 5, tr.Total())
	uassert.Equal(t, 3, tr.Longest())
	uassert.True(t, tr.HasCheckedIn(1))

	assertNoError(t, tr.Revoke(1))
	uassert.False(t, tr.HasCheckedIn(1))
	uassert.Equal(t, 4, tr.Total())
	uassert.Equal(t, 2, tr.Longest())

	assertError(t, tr.Revoke(1), "day not checked in")
	uassert.Equal(t, 2, tr.Longest())
}

func TestRevokeAffectsCurrent(t *testing.T) {
	tr := NewTracker(0, 0)
	assertNoError(t, tr.CheckIn(0))
	assertNoError(t, tr.CheckIn(secondsPerDay))
	assertNoError(t, tr.CheckIn(2*secondsPerDay))

	uassert.Equal(t, 3, tr.Current(2*secondsPerDay))

	assertNoError(t, tr.Revoke(1))
	uassert.Equal(t, 1, tr.Current(2*secondsPerDay))
	uassert.Equal(t, 1, tr.Longest())
}

func TestMissedSince(t *testing.T) {
	tr := NewTracker(0, 0)
	assertNoError(t, tr.CheckIn(2*secondsPerDay))
	assertNoError(t, tr.CheckIn(4*secondsPerDay))

	assertDays(t, []int64{1, 3}, tr.MissedSince(1, 5*secondsPerDay))
	assertDays(t, []int64{3}, tr.MissedSince(3, 5*secondsPerDay))
	assertDays(t, []int64{1, 3}, tr.MissedSince(1, 4*secondsPerDay))
	assertDays(t, []int64{1}, tr.MissedSince(1, 2*secondsPerDay))
	assertDays(t, []int64{0}, tr.MissedSince(-10, 1*secondsPerDay))
	assertDays(t, []int64{}, tr.MissedSince(4, 4*secondsPerDay))
	assertDays(t, []int64{}, tr.MissedSince(5, 5*secondsPerDay))
}

func TestTimezoneOffset(t *testing.T) {
	tr := NewTracker(0, 3600)

	assertError(t, tr.CheckIn(-2*3600), "check-in before start")
	assertError(t, tr.CheckIn(-1), "check-in before start")

	assertNoError(t, tr.CheckIn(22*3600+1800))
	uassert.True(t, tr.HasCheckedIn(0))

	assertNoError(t, tr.CheckIn(23*3600))
	uassert.True(t, tr.HasCheckedIn(1))
	uassert.Equal(t, 2, tr.Total())

	assertError(t, tr.CheckIn(23*3600+60), "duplicate check-in")

	uassert.Equal(t, 1, tr.Current(22*3600+1800))
	uassert.Equal(t, 2, tr.Current(23*3600))
}

func TestZeroValueTracker(t *testing.T) {
	var tr Tracker

	assertError(t, tr.CheckIn(-1), "check-in before start")
	assertNoError(t, tr.CheckIn(0))
	uassert.True(t, tr.HasCheckedIn(0))
	uassert.Equal(t, 1, tr.Total())
	uassert.Equal(t, 1, tr.Current(0))
	uassert.Equal(t, 1, tr.Longest())
}
