package streak

import (
	"strings"
	"testing"
)

func TestNewTrackerValidation(t *testing.T) {
	if _, err := NewTracker(0, 3600, 900, 1000); err != ErrInvalidTarget {
		t.Fatalf("expected ErrInvalidTarget for target=0, got %v", err)
	}
	if _, err := NewTracker(366, 3600, 900, 1000); err != ErrInvalidTarget {
		t.Fatalf("expected ErrInvalidTarget for target=366, got %v", err)
	}
	if _, err := NewTracker(5, 59, 0, 1000); err != ErrInvalidWindow {
		t.Fatalf("expected ErrInvalidWindow for window=59, got %v", err)
	}
	if _, err := NewTracker(5, 3600, -1, 1000); err != ErrInvalidCooldown {
		t.Fatalf("expected ErrInvalidCooldown for cooldown=-1, got %v", err)
	}
	if _, err := NewTracker(5, 3600, 3600, 1000); err != ErrInvalidCooldown {
		t.Fatalf("expected ErrInvalidCooldown for cooldown==window, got %v", err)
	}
	if _, err := NewTracker(5, 3600, 900, 0); err != ErrInvalidTimestamp {
		t.Fatalf("expected ErrInvalidTimestamp for now=0, got %v", err)
	}

	tr, err := NewTracker(7, 86400, DefaultCooldownSecs(86400), 1700000000)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if tr.Status != StatusActive {
		t.Fatalf("expected active, got %s", tr.Status)
	}
	if tr.CooldownSecs != MaxDefaultCD {
		t.Fatalf("expected capped default cooldown %d, got %d", MaxDefaultCD, tr.CooldownSecs)
	}
	if tr.DeadlineUnix() != 1700000000+86400 {
		t.Fatalf("unexpected initial deadline: %d", tr.DeadlineUnix())
	}
	if tr.NextAllowedCheckInUnix() != 1700000000 {
		t.Fatalf("expected immediate first check-in allowed")
	}
}

func TestDefaultCooldownSecs(t *testing.T) {
	if got := DefaultCooldownSecs(2); got != 0 {
		t.Fatalf("expected 0 for tiny window, got %d", got)
	}
	if got := DefaultCooldownSecs(3600); got != 900 {
		t.Fatalf("expected 900 for 1h window, got %d", got)
	}
	if got := DefaultCooldownSecs(86400); got != MaxDefaultCD {
		t.Fatalf("expected %d for 24h window, got %d", MaxDefaultCD, got)
	}
}

func TestFullCheckInLifecycleAndCooldown(t *testing.T) {
	start := int64(1700000000)
	window := int64(3600)  // 1 hour
	cooldown := int64(900) // 15 minutes
	tr, err := NewTracker(3, window, cooldown, start)
	if err != nil {
		t.Fatalf("NewTracker failed: %v", err)
	}

	// Rewind before creation rejected.
	if err := tr.RecordCheckIn(start - 1); err != ErrTimestampRewind {
		t.Fatalf("expected ErrTimestampRewind, got %v", err)
	}

	// First check-in allowed immediately at start.
	if err := tr.RecordCheckIn(start); err != nil {
		t.Fatalf("first check-in failed: %v", err)
	}
	if tr.Count != 1 || tr.BestStreak != 1 || tr.Status != StatusActive {
		t.Fatalf("unexpected state after check-in 1: %+v", tr)
	}
	if tr.CooldownRemainingSecs(start+300) != 600 {
		t.Fatalf("expected 600s cooldown remaining, got %d", tr.CooldownRemainingSecs(start+300))
	}

	// Check-in during cooldown must fail without mutating state.
	if err := tr.RecordCheckIn(start + cooldown - 1); err != ErrCooldownActive {
		t.Fatalf("expected ErrCooldownActive, got %v", err)
	}
	if tr.Count != 1 {
		t.Fatalf("failed check-in mutated Count to %d", tr.Count)
	}

	// Rewind before LastCheckInUnix must fail.
	if err := tr.RecordCheckIn(start - 10); err != ErrTimestampRewind {
		t.Fatalf("expected ErrTimestampRewind, got %v", err)
	}

	// Second check-in right at exact deadline boundary (inclusive) succeeds!
	t2 := start + window
	if err := tr.RecordCheckIn(t2); err != nil {
		t.Fatalf("boundary check-in at exact deadline failed: %v", err)
	}
	if tr.Count != 2 || tr.BestStreak != 2 || tr.DeadlineUnix() != t2+window {
		t.Fatalf("unexpected state after check-in 2: %+v", tr)
	}
	if tr.RemainingSecs(t2+600) != 3000 {
		t.Fatalf("expected 3000s remaining, got %d", tr.RemainingSecs(t2+600))
	}

	// Third check-in completes the streak.
	t3 := t2 + cooldown
	if err := tr.RecordCheckIn(t3); err != nil {
		t.Fatalf("third check-in failed: %v", err)
	}
	if tr.Status != StatusCompleted || tr.CompletedAtUnix != t3 || tr.Count != 3 || tr.ProgressPercent() != 100 {
		t.Fatalf("expected completed tracker, got %+v", tr)
	}
	if tr.RemainingSecs(t3+10000) != 0 {
		t.Fatalf("completed tracker should have 0 remaining secs")
	}
	if tr.IsExpired(t3 + 999999) {
		t.Fatalf("completed tracker must never report expired")
	}

	// Extra check-in after completion fails.
	if err := tr.RecordCheckIn(t3 + cooldown); err != ErrAlreadyCompleted {
		t.Fatalf("expected ErrAlreadyCompleted, got %v", err)
	}

	// Marking completed tracker expired fails.
	if err := tr.MarkExpired(t3 + 999999); err != ErrCannotExpireDone {
		t.Fatalf("expected ErrCannotExpireDone, got %v", err)
	}
}

func TestExpiryRules(t *testing.T) {
	start := int64(1700000000)
	tr, err := NewTracker(3, 3600, 600, start)
	if err != nil {
		t.Fatalf("NewTracker failed: %v", err)
	}

	// Cannot expire at or before deadline.
	if err := tr.MarkExpired(start + 3600); err != ErrNotExpiredYet {
		t.Fatalf("expected ErrNotExpiredYet at exact deadline, got %v", err)
	}
	if tr.EffectiveStatus(start+3600) != StatusActive {
		t.Fatalf("expected active at exact deadline")
	}

	// One second past deadline -> effective status is expired.
	past := start + 3601
	if !tr.IsExpired(past) || tr.EffectiveStatus(past) != StatusExpired {
		t.Fatalf("expected expired at deadline+1")
	}
	if tr.RemainingSecs(past) != 0 {
		t.Fatalf("expected 0 remaining secs past deadline")
	}
	if err := tr.RecordCheckIn(past); err != ErrWindowExpired {
		t.Fatalf("expected ErrWindowExpired, got %v", err)
	}

	// MarkExpired succeeds past deadline.
	if err := tr.MarkExpired(past); err != nil {
		t.Fatalf("MarkExpired failed: %v", err)
	}
	if tr.Status != StatusExpired {
		t.Fatalf("expected StatusExpired, got %s", tr.Status)
	}

	// Double expire fails.
	if err := tr.MarkExpired(past + 10); err != ErrAlreadyExpired {
		t.Fatalf("expected ErrAlreadyExpired, got %v", err)
	}

	// Check-in on explicitly expired tracker fails.
	if err := tr.RecordCheckIn(past + 10); err != ErrAlreadyExpired {
		t.Fatalf("expected ErrAlreadyExpired on check-in, got %v", err)
	}
}

func TestRenderersDeterministic(t *testing.T) {
	bar := RenderProgressBar(6, 10, 10)
	if bar != "[██████░░░░] 6/10 (60%)" {
		t.Fatalf("unexpected progress bar: %s", bar)
	}
	if got := RenderProgressBar(-1, 5, 5); got != "[░░░░░] 0/5 (0%)" {
		t.Fatalf("unexpected clamped low bar: %s", got)
	}
	if got := RenderProgressBar(9, 5, 5); got != "[█████] 5/5 (100%)" {
		t.Fatalf("unexpected clamped high bar: %s", got)
	}
	if got := RenderProgressBar(1, 0, 4); got != "[░░░░] 0/0 (0%)" {
		t.Fatalf("unexpected zero target bar: %s", got)
	}

	gridActive := RenderStreakGrid(2, 5, 3, false)
	expectedActive := "🟩🟩🟨\n⬜⬜"
	if gridActive != expectedActive {
		t.Fatalf("expected %q, got %q", expectedActive, gridActive)
	}

	gridExpired := RenderStreakGrid(2, 5, 3, true)
	expectedExpired := "🟩🟩🟥\n⬜⬜"
	if gridExpired != expectedExpired {
		t.Fatalf("expected %q, got %q", expectedExpired, gridExpired)
	}

	gridDone := RenderStreakGrid(3, 3, 7, false)
	if gridDone != "🟩🟩🟩" {
		t.Fatalf("expected 3 green squares, got %q", gridDone)
	}

	if got := FormatDuration(0); got != "0s" {
		t.Fatalf("expected 0s, got %s", got)
	}
	if got := FormatDuration(45); got != "45s" {
		t.Fatalf("expected 45s, got %s", got)
	}
	if got := FormatDuration(3665); got != "1h 1m" {
		t.Fatalf("expected 1h 1m, got %s", got)
	}
	if got := FormatDuration(2*86400 + 4*3600 + 15*60); got != "2d 4h 15m" {
		t.Fatalf("expected 2d 4h 15m, got %s", got)
	}

	tr, _ := NewTracker(4, 3600, 600, 1700000000)
	_ = tr.RecordCheckIn(1700000000)
	summary := tr.RenderSummary(1700001800)
	if !strings.Contains(summary, "1/4 (25%)") || !strings.Contains(summary, "**ACTIVE**") || !strings.Contains(summary, "🟩🟨⬜⬜") {
		t.Fatalf("unexpected summary:\n%s", summary)
	}
}
