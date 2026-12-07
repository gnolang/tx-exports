package susucircle

import (
	"testing"
	"time"
)

func TestValidateRoundMinutes(t *testing.T) {
	tests := []struct {
		minutes int
		want    error
	}{
		{1, nil},
		{60, nil},
		{7 * 24 * 60, nil},
		{MaxRoundMinutes, nil},
		{0, ErrRoundTooShort},
		{-10, ErrRoundTooShort},
		{MaxRoundMinutes + 1, ErrRoundTooLong},
	}
	for _, tc := range tests {
		if got := ValidateRoundMinutes(tc.minutes); got != tc.want {
			t.Errorf("ValidateRoundMinutes(%d) = %v, want %v", tc.minutes, got, tc.want)
		}
	}
}

func TestRoundDeadline(t *testing.T) {
	start := time.Date(2026, 12, 6, 20, 0, 0, 0, time.UTC)
	tests := []struct {
		minutes int
		want    time.Time
	}{
		{1, start.Add(time.Minute)},
		{90, start.Add(90 * time.Minute)},
		{7 * 24 * 60, start.Add(7 * 24 * time.Hour)},
	}
	for _, tc := range tests {
		if got := RoundDeadline(start, tc.minutes); !got.Equal(tc.want) {
			t.Errorf("RoundDeadline(+%dm) = %s, want %s", tc.minutes, got, tc.want)
		}
	}
	defer func() {
		if recover() == nil {
			t.Error("RoundDeadline accepted a 0-minute round")
		}
	}()
	RoundDeadline(start, 0)
}

func TestIsLateAndCanResolve(t *testing.T) {
	deadline := time.Date(2026, 12, 6, 21, 0, 0, 0, time.UTC)
	before := deadline.Add(-time.Second)
	after := deadline.Add(time.Second)

	if IsLate(before, deadline) || IsLate(deadline, deadline) {
		t.Error("paying up to and including the deadline must be on time")
	}
	if !IsLate(after, deadline) {
		t.Error("paying after the deadline must be late")
	}

	tests := []struct {
		name       string
		now        time.Time
		paid, size int
		want       error
	}{
		{"overdue and short", after, 2, 4, nil},
		{"overdue, nobody paid", after, 0, 4, nil},
		{"short but still on time", before, 2, 4, ErrNotOverdue},
		{"exactly at deadline", deadline, 2, 4, ErrNotOverdue},
		{"funded and overdue", after, 4, 4, ErrRoundFunded},
		{"funded and on time", before, 4, 4, ErrRoundFunded},
	}
	for _, tc := range tests {
		if got := CanResolve(tc.now, deadline, tc.paid, tc.size); got != tc.want {
			t.Errorf("%s: CanResolve = %v, want %v", tc.name, got, tc.want)
		}
	}
}
