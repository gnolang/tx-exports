package leashpolicy

import (
	"testing"
	"time"
)

var t0 = time.Unix(1_800_000_000, 0).UTC()

const G int64 = 1_000_000 // 1 GNOT in ugnot

func basePolicy() Policy {
	p, err := NewPolicy(5*G, 15*G, 3600, 10, 3, 7*24*3600, t0)
	if err != nil {
		panic(err)
	}
	return p
}

func TestNewPolicy(t *testing.T) {
	cases := []struct {
		name                         string
		perTx, winCap, winSecs       int64
		maxTx, trip                  int
		ttl                          int64
		want                         error
	}{
		{"valid", 5 * G, 15 * G, 3600, 10, 3, 86400, nil},
		{"per_tx_zero", 0, 15 * G, 3600, 10, 3, 86400, ErrPerTxCap},
		{"per_tx_negative", -1, 15 * G, 3600, 10, 3, 86400, ErrPerTxCap},
		{"window_cap_over_max", 5 * G, MaxCap + 1, 3600, 10, 3, 86400, ErrWindowCap},
		{"per_tx_gt_window_cap", 20 * G, 15 * G, 3600, 10, 3, 86400, ErrCapOrder},
		{"window_too_short", 5 * G, 15 * G, 59, 10, 3, 86400, ErrWindow},
		{"window_too_long", 5 * G, 15 * G, MaxWindowSecs + 1, 10, 3, 86400, ErrWindow},
		{"window_huge_no_overflow", 5 * G, 15 * G, 1 << 62, 10, 3, 86400, ErrWindow},
		{"max_tx_zero", 5 * G, 15 * G, 3600, 0, 3, 86400, ErrMaxTx},
		{"max_tx_over_ring", 5 * G, 15 * G, 3600, 51, 3, 86400, ErrMaxTx},
		{"trip_zero", 5 * G, 15 * G, 3600, 10, 0, 86400, ErrTripAfter},
		{"trip_over_ring", 5 * G, 15 * G, 3600, 10, 21, 86400, ErrTripAfter},
		{"ttl_too_long", 5 * G, 15 * G, 3600, 10, 3, MaxTTLSecs + 1, ErrTTL},
		{"ttl_huge_no_overflow", 5 * G, 15 * G, 3600, 10, 3, 1 << 62, ErrTTL},
	}
	for _, c := range cases {
		_, err := NewPolicy(c.perTx, c.winCap, c.winSecs, c.maxTx, c.trip, c.ttl, t0)
		if err != c.want {
			t.Errorf("%s: got %v want %v", c.name, err, c.want)
		}
	}
}

func TestEvaluate(t *testing.T) {
	p := basePolicy()
	at := func(secs int64) time.Time { return t0.Add(time.Duration(secs) * time.Second) }
	cases := []struct {
		name    string
		recent  []SpendRecord
		amount  int64
		allowed bool
		balance int64
		now     time.Time
		want    Reason
	}{
		{"ok_simple", nil, 4 * G, true, 50 * G, at(10), ReasonOK},
		{"zero_amount", nil, 0, true, 50 * G, at(10), ReasonInvalidAmount},
		{"negative_amount", nil, -5 * G, true, 50 * G, at(10), ReasonInvalidAmount},
		{"invalid_beats_payee", nil, -1, false, 50 * G, at(10), ReasonInvalidAmount},
		{"expired_exact_boundary", nil, 1 * G, true, 50 * G, p.Expires, ReasonExpired},
		{"payee_not_allowed", nil, 1 * G, false, 50 * G, at(10), ReasonPayeeNotAllowed},
		{"payee_beats_tx_cap", nil, 50 * G, false, 50 * G, at(10), ReasonPayeeNotAllowed},
		{"over_tx_cap", nil, 5*G + 1, true, 50 * G, at(10), ReasonOverTxCap},
		{"exact_tx_cap_ok", nil, 5 * G, true, 50 * G, at(10), ReasonOK},
		{"window_exhausted", []SpendRecord{{at(1), 5 * G}, {at(2), 5 * G}, {at(3), 5 * G}}, 1, true, 50 * G, at(10), ReasonWindowExhausted},
		{"window_exact_fill_ok", []SpendRecord{{at(1), 5 * G}, {at(2), 5 * G}}, 5 * G, true, 50 * G, at(10), ReasonOK},
		{"sliding_no_boundary_burst", []SpendRecord{{at(3590), 5 * G}, {at(3591), 5 * G}, {at(3592), 5 * G}}, 5 * G, true, 50 * G, at(3610), ReasonWindowExhausted},
		{"sliding_expires_old_spend", []SpendRecord{{at(10), 5 * G}, {at(11), 5 * G}, {at(12), 5 * G}}, 5 * G, true, 50 * G, at(3610), ReasonOK},
		{"cutoff_is_exclusive", []SpendRecord{{at(0), 15 * G}}, 1, true, 50 * G, at(3600), ReasonOK},
		{"future_spend_ignored", []SpendRecord{{at(100), 15 * G}}, 1, true, 50 * G, at(50), ReasonOK},
		{"insufficient_balance", nil, 5 * G, true, 4 * G, at(10), ReasonInsufficientBalance},
		{"window_beats_balance", []SpendRecord{{at(1), 15 * G}}, 1, true, 0, at(10), ReasonWindowExhausted},
	}
	for _, c := range cases {
		d := Evaluate(p, c.recent, Request{Amount: c.amount, PayeeAllowed: c.allowed, Balance: c.balance, Now: c.now})
		if d.Reason != c.want || d.OK != (c.want == ReasonOK) {
			t.Errorf("%s: got %+v want %s", c.name, d, c.want)
		}
	}
}

func TestTooManyTx(t *testing.T) {
	p, _ := NewPolicy(1*G, 100*G, 3600, 3, 3, 86400, t0)
	recent := []SpendRecord{{t0.Add(1 * time.Second), 1}, {t0.Add(2 * time.Second), 1}, {t0.Add(3 * time.Second), 1}}
	d := Evaluate(p, recent, Request{Amount: 1, PayeeAllowed: true, Balance: 100 * G, Now: t0.Add(4 * time.Second)})
	if d.Reason != ReasonTooManyTx {
		t.Errorf("got %s want too_many_tx", d.Reason)
	}
}

func TestCountsTowardTrip(t *testing.T) {
	cases := map[Reason]bool{
		ReasonOK: false, ReasonInvalidAmount: true, ReasonExpired: false, ReasonPayeeNotAllowed: true,
		ReasonOverTxCap: true, ReasonTooManyTx: true, ReasonWindowExhausted: true, ReasonInsufficientBalance: false,
	}
	for r, want := range cases {
		if CountsTowardTrip(r) != want {
			t.Errorf("%s: want %v", r, want)
		}
	}
}

func TestShouldTrip(t *testing.T) {
	p := basePolicy() // TripAfter 3, window 1h
	at := func(secs int64) time.Time { return t0.Add(time.Duration(secs) * time.Second) }
	if ShouldTrip(p, []time.Time{at(1), at(2)}, at(3)) {
		t.Error("2 denials must not trip")
	}
	if !ShouldTrip(p, []time.Time{at(1), at(2), at(3)}, at(3)) {
		t.Error("3 denials must trip")
	}
	if ShouldTrip(p, []time.Time{at(1), at(2), at(3700)}, at(3700)) {
		t.Error("denials outside window must not count")
	}
}

func TestSpendRingSurvivesDenialFlood(t *testing.T) {
	// Separate rings: pushing 1000 denials cannot evict successful spends.
	var s SpendRing
	var d DenialRing
	s.Push(SpendRecord{t0, 15 * G})
	for i := 0; i < 1000; i++ {
		d.Push(t0)
	}
	if len(s.Slice()) != 1 || len(d.Slice()) != DenialRingSize {
		t.Errorf("spend=%d denial=%d", len(s.Slice()), len(d.Slice()))
	}
}

func TestSpendRingWrap(t *testing.T) {
	var r SpendRing
	for i := 0; i < 55; i++ {
		r.Push(SpendRecord{t0.Add(time.Duration(i) * time.Second), int64(i)})
	}
	sl := r.Slice()
	if len(sl) != SpendRingSize || sl[0].Amount != 5 || sl[49].Amount != 54 {
		t.Errorf("wrap wrong: len=%d first=%d last=%d", len(sl), sl[0].Amount, sl[49].Amount)
	}
}

func TestAttemptLogNewestFirst(t *testing.T) {
	var l AttemptLog
	for i := 1; i <= 53; i++ {
		l.Push(Attempt{Amount: int64(i)})
	}
	n := l.Newest(100)
	if len(n) != AttemptLogSize || n[0].Seq != 53 || n[0].Amount != 53 || n[49].Seq != 4 || l.Total() != 53 {
		t.Errorf("log wrong: len=%d first=%d last=%d", len(n), n[0].Seq, n[49].Seq)
	}
}

func TestDenialRingReset(t *testing.T) {
	var d DenialRing
	d.Push(t0)
	d.Reset()
	if len(d.Slice()) != 0 {
		t.Error("reset failed")
	}
}

func TestSanitize(t *testing.T) {
	cases := []struct{ name, in, want string }{
		{"plain", "INV-1042 hosting Dec", "INV-1042 hosting Dec"},
		{"markdown_link", "[click](http://evil.example)", "clickhttp://evil.example"},
		{"table_and_heading", "| # ✅ Verified by owner", "✅ Verified by owner"},
		{"html", "<img src=x onerror=alert(1)>", "img src=x onerror=alert1"},
		{"backtick_breakout", "`code` **bold**", "code bold"},
		{"newlines", "line1\nline2\r\n", "line1line2"},
		{"bidi_override", "pay‮evil", "payevil"},
		{"zero_width", "a​b", "ab"},
		{"cap_64_runes", string(make([]rune, 0)) + repeat("é", 80), repeat("é", 64)},
		{"empty", "", ""},
	}
	for _, c := range cases {
		if got := Sanitize(c.in); got != c.want {
			t.Errorf("%s: got %q want %q", c.name, got, c.want)
		}
	}
}

func repeat(s string, n int) string {
	out := ""
	for i := 0; i < n; i++ {
		out += s
	}
	return out
}
