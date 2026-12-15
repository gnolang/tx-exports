package chit

import (
	"math"
	"testing"
)

func TestAcceptable(t *testing.T) {
	cases := []struct {
		name                  string
		now, deadline, margin int64
		want                  bool
	}{
		{"well before", 1000, 5000, 600, true},
		{"inside margin", 4500, 5000, 600, false},
		{"at margin edge", 4400, 5000, 600, false},
		{"just before edge", 4399, 5000, 600, true},
		{"expired", 6000, 5000, 600, false},
		{"negative margin acts as zero", 4999, 5000, -10, true},
		{"at deadline, no margin", 5000, 5000, 0, false},
		{"deadline at min int64", 1700000000, math.MinInt64 + 5, 600, false},
		{"now at min int64, deadline at max", math.MinInt64, math.MaxInt64, math.MaxInt64, true},
		{"huge margin", 0, math.MaxInt64, math.MaxInt64, false},
		{"now at max int64", math.MaxInt64, math.MaxInt64, 0, false},
	}
	for _, c := range cases {
		if got := Acceptable(c.now, c.deadline, c.margin); got != c.want {
			t.Errorf("%s: got %v, want %v", c.name, got, c.want)
		}
	}
}

func TestEnd(t *testing.T) {
	cases := []struct {
		name                string
		expiresAt, closedAt int64
		want                int64
	}{
		{"not closed", 100000, 0, 100000},
		{"closed before expiry", 100000, 50000, 50000},
		{"closed one second before expiry", 100000, 99999, 99999},
		{"closed at expiry", 100000, 100000, 100000},
		{"closed after expiry", 100000, 200000, 100000},
		{"negative close ignored", 100000, -5, 100000},
	}
	for _, c := range cases {
		if got := End(c.expiresAt, c.closedAt); got != c.want {
			t.Errorf("%s: got %d, want %d", c.name, got, c.want)
		}
	}
}

func TestDeadline(t *testing.T) {
	if DisputeWindow != 86400 {
		t.Fatalf("DisputeWindow is %d, want 24 hours", DisputeWindow)
	}
	cases := []struct {
		name                string
		expiresAt, closedAt int64
		want                int64
	}{
		{"not closed: window after expiry", 100000, 0, 100000 + DisputeWindow},
		{"closed early: window after close", 100000, 50000, 50000 + DisputeWindow},
		{"closed in the last second", 100000, 99999, 99999 + DisputeWindow},
		{"closed after expiry", 100000, 200000, 100000 + DisputeWindow},
		{"last value that fits", math.MaxInt64 - DisputeWindow, 0, math.MaxInt64},
		{"saturates past max", math.MaxInt64 - DisputeWindow + 1, 0, math.MaxInt64},
		{"max values", math.MaxInt64, math.MaxInt64 - 1, math.MaxInt64},
	}
	for _, c := range cases {
		if got := Deadline(c.expiresAt, c.closedAt); got != c.want {
			t.Errorf("%s: got %d, want %d", c.name, got, c.want)
		}
	}
}
