package tabpolicy

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

const day = int64(86400)

func pol() Policy { return Policy{PeriodCap: 1000, PeriodSeconds: day, ExpiresAt: 0} }

func okReq(now, amount int64) Request {
	return Request{Now: now, Amount: amount, PayeeAllowed: true, Available: 1 << 40}
}

func TestValidate(t *testing.T) {
	now := int64(1_000_000)
	cases := []struct {
		name string
		p    Policy
		want error
	}{
		{"ok never expires", Policy{1, 60, 0}, nil},
		{"ok max period", Policy{1, MaxPeriodSeconds, now + 1}, nil},
		{"zero cap", Policy{0, day, 0}, ErrCap},
		{"negative cap", Policy{-5, day, 0}, ErrCap},
		{"period too short", Policy{1, 59, 0}, ErrPeriod},
		{"period too long", Policy{1, MaxPeriodSeconds + 1, 0}, ErrPeriod},
		{"expiry now", Policy{1, day, now}, ErrExpiry},
		{"expiry past", Policy{1, day, now - 1}, ErrExpiry},
	}
	for _, c := range cases {
		got := c.p.Validate(now)
		if got != c.want {
			t.Errorf("%s: got %v want %v", c.name, got, c.want)
		}
	}
}

func TestWindowStart(t *testing.T) {
	p := pol()
	anchor := int64(500)
	uassert.Equal(t, anchor, WindowStart(p, anchor, 0))
	uassert.Equal(t, anchor, WindowStart(p, anchor, anchor))
	uassert.Equal(t, anchor, WindowStart(p, anchor, anchor+day-1))
	uassert.Equal(t, anchor+day, WindowStart(p, anchor, anchor+day))
	uassert.Equal(t, anchor+3*day, WindowStart(p, anchor, anchor+3*day+17))
}

func TestRollResetsOnlyOnNewPeriod(t *testing.T) {
	p := pol()
	w := Window{Start: 0, Spent: 700}
	w2 := Roll(p, w, 0, day-1)
	uassert.Equal(t, int64(700), w2.Spent)
	w3 := Roll(p, w, 0, day)
	uassert.Equal(t, int64(0), w3.Spent)
	uassert.Equal(t, day, w3.Start)
	// Skipping several idle periods still lands on the right boundary.
	w4 := Roll(p, w3, 0, 10*day+5)
	uassert.Equal(t, 10*day, w4.Start)
}

func TestCheckOrderAndReasons(t *testing.T) {
	p := Policy{PeriodCap: 1000, PeriodSeconds: day, ExpiresAt: 5000}
	w := Window{Start: 0, Spent: 900}
	base := Request{Now: 100, Amount: 50, PayeeAllowed: true, Available: 10_000}

	eqR(t, OK, Check(p, w, base))

	r := base
	r.Frozen, r.PayeeAllowed, r.Amount = true, false, 999999
	eqR(t, DenyFrozen, Check(p, w, r), "frozen beats everything")

	r = base
	r.Now, r.PayeeAllowed = 5000, false
	eqR(t, DenyExpired, Check(p, w, r), "expiry is inclusive and beats payee")

	r = base
	r.PayeeAllowed, r.Amount = false, 999999
	eqR(t, DenyPayee, Check(p, w, r), "payee beats cap")

	r = base
	r.Amount, r.Available = 101, 0
	eqR(t, DenyOverPeriodCap, Check(p, w, r), "cap beats funds")

	r = base
	r.Amount = 100
	eqR(t, OK, Check(p, w, r), "exactly the remaining cap is allowed")

	r = base
	r.Available = 49
	eqR(t, DenyNoFunds, Check(p, w, r))
}

func TestCheckNoOverflow(t *testing.T) {
	p := Policy{PeriodCap: 9_000_000_000_000_000_000, PeriodSeconds: day}
	w := Window{Spent: 8_999_999_999_999_999_000}
	r := okReq(1, 9_223_372_036_854_775_807) // max int64
	eqR(t, DenyOverPeriodCap, Check(p, w, r))
}

func TestApply(cur realm, t *testing.T) {
	p := pol()
	w := Apply(p, Window{Start: 0}, 400)
	w = Apply(p, w, 600)
	uassert.Equal(t, int64(1000), w.Spent)
	uassert.Equal(t, int64(0), Remaining(p, w))
	uassert.PanicsWithMessage(t, cur, "tabpolicy: Apply would exceed the period cap", func() { Apply(p, w, 1) })
	uassert.PanicsWithMessage(t, cur, "tabpolicy: Apply would exceed the period cap", func() { Apply(p, Window{}, 0) })
}

// TestInvariantNeverExceedsCap drives a deterministic pseudo-random stream
// of requests through Check/Roll/Apply and asserts that no window ever
// holds more than the cap and that every allowed spend fit the cap.
func TestInvariantNeverExceedsCap(t *testing.T) {
	p := Policy{PeriodCap: 777, PeriodSeconds: 3600}
	anchor := int64(1_700_000_000)
	w := Window{Start: anchor}
	seed := uint64(42)
	next := func() uint64 {
		seed = seed*6364136223846793005 + 1442695040888963407
		return seed >> 33
	}
	now := anchor
	allowed, denied := 0, 0
	for i := 0; i < 2000; i++ {
		now += int64(next() % 900)
		amount := int64(next()%400) + 1
		w = Roll(p, w, anchor, now)
		before := w.Spent
		reason := Check(p, w, okReq(now, amount))
		if reason == OK {
			w = Apply(p, w, amount)
			allowed++
		} else {
			eqR(t, DenyOverPeriodCap, reason)
			uassert.True(t, before+amount > p.PeriodCap)
			denied++
		}
		if w.Spent > p.PeriodCap || w.Spent < 0 {
			t.Fatalf("invariant broken at step %d: spent %d", i, w.Spent)
		}
		if w.Start > now || now-w.Start >= p.PeriodSeconds {
			t.Fatalf("window does not contain now at step %d", i)
		}
	}
	uassert.True(t, allowed > 100 && denied > 100, "stream should exercise both paths")
}

func eqR(t *testing.T, want, got Reason, msgs ...string) {
	t.Helper()
	uassert.Equal(t, string(want), string(got), msgs...)
}
