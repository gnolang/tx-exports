package pm

import (
	"testing"
	"time"
)

func mk(t *testing.T) *Market {
	t.Helper()
	now := time.Unix(1700000000, 0).UTC()
	m, err := NewMarket(1, "Will BTC close above $100k on Dec 31?", []string{"Yes", "No"}, "crypto", "coinmarketcap.com", now.Add(24*time.Hour), now, 1000)
	if err != nil {
		t.Fatalf("NewMarket: %v", err)
	}
	return m
}

func TestNewMarketValidation(t *testing.T) {
	now := time.Unix(1700000000, 0).UTC()
	future := now.Add(time.Hour)
	cases := []struct {
		name     string
		question string
		outcomes []string
		close    time.Time
		minBet   int64
		wantErr  error
	}{
		{"empty question", "", []string{"a", "b"}, future, 1000, ErrEmptyQuestion},
		{"one outcome", "q", []string{"a"}, future, 1000, ErrTooFewOutcomes},
		{"seven outcomes", "q", []string{"a", "b", "c", "d", "e", "f", "g"}, future, 1000, ErrTooManyOutcomes},
		{"blank outcome", "q", []string{"a", " "}, future, 1000, ErrEmptyOutcome},
		{"dup outcome", "q", []string{"Yes", "yes"}, future, 1000, ErrDupOutcome},
		{"close in past", "q", []string{"a", "b"}, now.Add(-time.Hour), 1000, ErrCloseInPast},
		{"min bet too low", "q", []string{"a", "b"}, future, 999, ErrMinBetTooLow},
		{"ok", "q", []string{"a", "b"}, future, 1000, nil},
	}
	for _, c := range cases {
		_, err := NewMarket(1, c.question, c.outcomes, "cat", "src", c.close, now, c.minBet)
		if err != c.wantErr {
			t.Errorf("%s: got err %v, want %v", c.name, err, c.wantErr)
		}
	}
}

func TestParimutuelPayout(t *testing.T) {
	m := mk(t)
	// 3 GNOT on Yes, 1 GNOT on No (in ugnot)
	m.Stake(0, 3000000)
	m.Stake(1, 1000000)
	fee := m.Resolve(0, "BTC closed at $104k")
	// losing pool 1 GNOT; fee 2% = 0.02 GNOT; distributable 0.98
	if fee != 20000 {
		t.Fatalf("fee: got %d, want 20000", fee)
	}
	// winner with full winning pool gets stake + whole distributable
	got := m.Payout(3000000)
	if got != 3000000+980000 {
		t.Fatalf("payout: got %d, want %d", got, 3980000)
	}
	// losing stake pays nothing
	if p := m.Payout(0); p != 0 {
		t.Fatalf("zero stake payout: got %d", p)
	}
}

func TestPayoutProRataAndDust(t *testing.T) {
	m := mk(t)
	m.Stake(0, 1000000) // Yes: two winners, 1 and 3
	m.Stake(0, 3000000)
	m.Stake(1, 3000000) // No loses 3
	fee := m.Resolve(0, "note")
	if fee != 60000 {
		t.Fatalf("fee: got %d, want 60000", fee)
	}
	p1 := m.Payout(1000000) // 1 + 2.94*0.25
	p3 := m.Payout(3000000) // 3 + 2.94*0.75
	if p1 != 1000000+735000 {
		t.Fatalf("p1: got %d, want 1735000", p1)
	}
	if p3 != 3000000+2205000 {
		t.Fatalf("p3: got %d, want 5205000", p3)
	}
	// total paid <= total staked - fee (dust never negative)
	total := int64(7000000)
	if p1+p3+fee > total {
		t.Fatalf("overpay: %d + %d + %d > %d", p1, p3, fee, total)
	}
}

func TestValidateBet(t *testing.T) {
	m := mk(t)
	openTime := m.CloseTime.Add(-time.Hour)
	if err := m.ValidateBet(0, 1000, openTime); err != nil {
		t.Fatalf("valid bet rejected: %v", err)
	}
	if err := m.ValidateBet(2, 1000, openTime); err != ErrBadOutcome {
		t.Fatalf("bad outcome: %v", err)
	}
	if err := m.ValidateBet(0, 999, openTime); err != ErrBetTooSmall {
		t.Fatalf("small bet: %v", err)
	}
	if err := m.ValidateBet(0, 1000, m.CloseTime.Add(time.Second)); err != ErrMarketClosed {
		t.Fatalf("late bet: %v", err)
	}
	m.Resolve(0, "x")
	if err := m.ValidateBet(0, 1000, openTime); err != ErrMarketNotOpen {
		t.Fatalf("resolved market bet: %v", err)
	}
}

func TestValidateResolve(t *testing.T) {
	m := mk(t)
	if err := m.ValidateResolve(0, m.CloseTime.Add(-time.Second)); err != ErrNotClosed {
		t.Fatalf("early resolve: %v", err)
	}
	if err := m.ValidateResolve(0, m.CloseTime.Add(time.Second)); err != nil {
		t.Fatalf("resolve at close: %v", err)
	}
	if err := m.ValidateResolve(7, m.CloseTime.Add(time.Second)); err != ErrBadOutcome {
		t.Fatalf("bad outcome resolve: %v", err)
	}
}

func TestOddsAndMultipliers(t *testing.T) {
	m := mk(t)
	if got := m.OddsText(0); got != "0%" {
		t.Fatalf("empty odds: %s", got)
	}
	m.Stake(0, 3000000)
	m.Stake(1, 1000000)
	if got := m.OddsText(0); got != "75%" {
		t.Fatalf("odds: got %s, want 75%%", got)
	}
	// Yes pool 3, losing 1, distributable .98 -> (3+.98)/3 = x1.326 -> x1.326
	if got := m.MultiplierText(0); got != "x1.326" {
		t.Fatalf("multiplier: got %s, want x1.326", got)
	}
	// No pool 1, losing 3, distributable 3*.98=2.94 -> (1+2.94)/1 = x3.94
	if got := m.MultiplierText(1); got != "x3.94" {
		t.Fatalf("multiplier No: got %s, want x3.94", got)
	}
	if got := m.MultiplierText(5); got != "-" {
		t.Fatalf("oob multiplier: got %s", got)
	}
}

func TestStatusString(t *testing.T) {
	if Open.String() != "open" || Resolved.String() != "resolved" || Void.String() != "void" {
		t.Fatal("status strings")
	}
}
