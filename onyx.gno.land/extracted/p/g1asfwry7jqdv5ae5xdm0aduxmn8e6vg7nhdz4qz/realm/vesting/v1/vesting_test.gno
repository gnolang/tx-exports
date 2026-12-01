package vesting

import "testing"

func TestCliffAndPartialClaims(t *testing.T) {
	if _, ok := New(10, 100, 99, 110); ok {
		t.Fatal("an earlier cliff must be rejected")
	}
	schedule, valid := New(101, 100, 105, 110)
	if !valid || schedule.Vested(104) != 0 || schedule.Vested(105) != 50 || schedule.Vested(110) != 101 {
		t.Fatal("incorrect vesting boundary or rounding")
	}
	claimed, ok := schedule.Claim(105, 40)
	if !ok || claimed.Available(105) != 10 || schedule.Available(105) != 50 || claimed.Available(104) != 0 {
		t.Fatal("claim must advance only the returned schedule")
	}
	if _, ok := claimed.Claim(105, 11); ok {
		t.Fatal("claim exceeded vested balance")
	}
	claimed, ok = claimed.Claim(110, 61)
	if !ok || claimed.Available(110) != 0 {
		t.Fatal("the final claim must settle exactly the full schedule")
	}
}

func TestLargeAmounts(t *testing.T) {
	const maximum int64 = 1<<63 - 1
	schedule, valid := New(maximum, 0, 0, maximum-1)
	if !valid || schedule.Vested((maximum-1)/2) != maximum/2 {
		t.Fatal("large schedules must use full-width multiplication")
	}
}
