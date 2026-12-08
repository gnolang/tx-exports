package vesting

import "testing"

func mustSchedule(t *testing.T, total, start, cliff, duration int64) Schedule {
	t.Helper()
	s, err := NewSchedule(total, start, cliff, duration)
	if err != nil {
		t.Fatalf("NewSchedule: %v", err)
	}
	return s
}

func TestValidation(t *testing.T) {
	if _, err := NewSchedule(0, 0, 0, 10); err != ErrBadTotal {
		t.Fatalf("want ErrBadTotal, got %v", err)
	}
	if _, err := NewSchedule(10, -1, 0, 10); err != ErrBadStart {
		t.Fatalf("want ErrBadStart, got %v", err)
	}
	if _, err := NewSchedule(10, 0, 0, 0); err != ErrBadDuration {
		t.Fatalf("want ErrBadDuration, got %v", err)
	}
	if _, err := NewSchedule(10, 0, 0, MaxDuration+1); err != ErrBadDuration {
		t.Fatalf("want ErrBadDuration for huge duration, got %v", err)
	}
	if _, err := NewSchedule(10, 0, 11, 10); err != ErrBadCliff {
		t.Fatalf("want ErrBadCliff, got %v", err)
	}
	if _, err := NewSchedule(10, 0, -1, 10); err != ErrBadCliff {
		t.Fatalf("want ErrBadCliff for negative cliff, got %v", err)
	}
}

func TestLinearNoCliff(t *testing.T) {
	s := mustSchedule(t, 1000, 100, 0, 100)
	cases := []struct{ h, want int64 }{{0, 0}, {99, 0}, {100, 0}, {101, 10}, {150, 500}, {199, 990}, {200, 1000}, {5000, 1000}}
	for _, c := range cases {
		if got := s.Vested(c.h); got != c.want {
			t.Fatalf("Vested(%d) = %d, want %d", c.h, got, c.want)
		}
	}
}

func TestCliff(t *testing.T) {
	s := mustSchedule(t, 1000, 100, 50, 100)
	if got := s.Vested(149); got != 0 {
		t.Fatalf("before cliff = %d, want 0", got)
	}
	if got := s.Vested(150); got != 500 {
		t.Fatalf("at cliff = %d, want 500", got)
	}
	if got := s.Vested(200); got != 1000 {
		t.Fatalf("at end = %d, want 1000", got)
	}
}

func TestCliffEqualsDuration(t *testing.T) {
	s := mustSchedule(t, 1000, 0, 100, 100)
	if got := s.Vested(99); got != 0 {
		t.Fatalf("got %d, want 0", got)
	}
	if got := s.Vested(100); got != 1000 {
		t.Fatalf("got %d, want 1000", got)
	}
}

func TestRoundingNeverExceedsTotal(t *testing.T) {
	s := mustSchedule(t, 10, 0, 0, 3)
	want := []int64{0, 3, 6, 10}
	for h := int64(0); h <= 3; h++ {
		if got := s.Vested(h); got != want[h] {
			t.Fatalf("Vested(%d) = %d, want %d", h, got, want[h])
		}
	}
}

func TestLargeValuesDoNotOverflow(t *testing.T) {
	total := int64(1_000_000_000_000_000_000) // 1e18
	s := mustSchedule(t, total, 0, 0, MaxDuration)
	if got := s.Vested(MaxDuration / 2); got < total/2-1 || got > total/2+1 {
		t.Fatalf("half-way = %d, want about %d", got, total/2)
	}
	if got := s.Vested(MaxDuration - 1); got <= 0 || got >= total {
		t.Fatalf("one block early = %d, want within (0, %d)", got, total)
	}
	if got := s.Vested(MaxDuration); got != total {
		t.Fatalf("at end = %d, want %d", got, total)
	}
}

func TestMonotonicAndBounded(t *testing.T) {
	for _, total := range []int64{1, 7, 10, 999, 1000003} {
		for _, dur := range []int64{1, 2, 3, 7, 100} {
			for cliff := int64(0); cliff <= dur; cliff += 1 + dur/3 {
				s := mustSchedule(t, total, 5, cliff, dur)
				prev := int64(0)
				for h := int64(0); h <= 5+dur+3; h++ {
					v := s.Vested(h)
					if v < prev {
						t.Fatalf("decreased: total=%d dur=%d cliff=%d h=%d %d<%d", total, dur, cliff, h, v, prev)
					}
					if v > total {
						t.Fatalf("exceeded total: %d > %d", v, total)
					}
					prev = v
				}
				if prev != total {
					t.Fatalf("never fully vested: total=%d dur=%d cliff=%d got %d", total, dur, cliff, prev)
				}
			}
		}
	}
}

func TestClaimable(t *testing.T) {
	s := mustSchedule(t, 1000, 0, 0, 100)
	if got := s.Claimable(50, 0); got != 500 {
		t.Fatalf("got %d, want 500", got)
	}
	if got := s.Claimable(50, 200); got != 300 {
		t.Fatalf("got %d, want 300", got)
	}
	if got := s.Claimable(50, 900); got != 0 {
		t.Fatalf("over-claimed should clamp to 0, got %d", got)
	}
}

func TestSplitConservesFunds(t *testing.T) {
	for _, total := range []int64{1, 10, 999, 1000003} {
		s := mustSchedule(t, total, 10, 4, 37)
		for h := int64(0); h <= 60; h++ {
			vested := s.Vested(h)
			for _, claimed := range []int64{0, vested / 2, vested} {
				r, snd := s.Split(h, claimed)
				if r < 0 || snd < 0 {
					t.Fatalf("negative split: r=%d s=%d", r, snd)
				}
				if claimed+r+snd != total {
					t.Fatalf("not conserved: total=%d h=%d claimed=%d r=%d s=%d", total, h, claimed, r, snd)
				}
			}
		}
	}
}

func TestCancelBeforeCliffRefundsEverything(t *testing.T) {
	s := mustSchedule(t, 1000, 100, 50, 100)
	r, snd := s.Split(120, 0)
	if r != 0 || snd != 1000 {
		t.Fatalf("got r=%d s=%d, want 0 and 1000", r, snd)
	}
}
