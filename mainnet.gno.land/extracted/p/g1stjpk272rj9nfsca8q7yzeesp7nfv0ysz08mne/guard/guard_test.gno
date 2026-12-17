package guard

import (
	"strings"
	"testing"
)

func mustPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	panicked := false
	func() {
		defer func() {
			if r := recover(); r != nil {
				panicked = true
			}
		}()
		fn()
	}()
	if !panicked {
		t.Fatalf("expected panic for %s", label)
	}
}

func TestFirewallGuardrails(t *testing.T) {
	fw := NewFirewall(Limits{
		MaxSinglePayout:  1000,
		WindowSpendLimit: 1500,
		WindowBlocks:     100,
		CooldownBlocks:   0,
	})

	fw.CheckAndRecord(1000)
	if fw.TotalSpent != 1000 || fw.PayoutCount != 1 {
		t.Fatalf("unexpected totals: spent=%d count=%d", fw.TotalSpent, fw.PayoutCount)
	}

	mustPanic(t, "single payout cap", func() { fw.CheckAndRecord(1001) })
	mustPanic(t, "window spend cap", func() { fw.CheckAndRecord(600) })

	fw.CheckAndRecord(500)
	if fw.WindowSpent != 1500 {
		t.Fatalf("expected window spent 1500, got %d", fw.WindowSpent)
	}

	fw.SetPaused(true)
	mustPanic(t, "paused circuit breaker", func() { fw.CheckAndRecord(1) })

	if out := fw.RenderJSON(); !strings.Contains(out, `"paused":true`) || !strings.Contains(out, `"total_spent":1500`) {
		t.Fatalf("unexpected guard json: %s", out)
	}
}
