package kilnswitch_v1

import (
	"testing"
)

func TestSetAndTripCircuitBreaker(t *testing.T) {
	fs := NewFlagSet()

	fs.Set("withdrawals", true, 100, "Initial launch", 10)
	if !fs.IsEnabled("withdrawals") {
		t.Fatal("expected withdrawals to be enabled")
	}
	if fs.Count() != 1 {
		t.Fatalf("expected count 1, got %d", fs.Count())
	}

	fs.Trip("withdrawals", "Oracle volatility detected", 25)
	if fs.IsEnabled("withdrawals") {
		t.Fatal("expected withdrawals to be disabled after Trip()")
	}

	cfg, ok := fs.Get("withdrawals")
	if !ok || cfg.Reason != "Oracle volatility detected" || cfg.UpdatedAt != 25 {
		t.Fatalf("unexpected flag config after trip: %+v", cfg)
	}
}

func TestRolloutPercentageDeterministic(t *testing.T) {
	fs := NewFlagSet()
	fs.Set("beta_swap", true, 50, "50% beta rollout", 100)

	alice := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")

	first := fs.IsEnabledForAddress("beta_swap", alice)
	second := fs.IsEnabledForAddress("beta_swap", alice)
	if first != second {
		t.Fatal("expected deterministic rollout result for same address")
	}

	fs.Set("beta_swap", true, 0, "0% rollout", 101)
	if fs.IsEnabledForAddress("beta_swap", alice) {
		t.Fatal("expected 0% rollout to return false")
	}

	fs.Set("beta_swap", true, 100, "100% rollout", 102)
	if !fs.IsEnabledForAddress("beta_swap", alice) {
		t.Fatal("expected 100% rollout to return true")
	}
}

func TestRequireActivePanicsWhenTripped(t *testing.T) {
	fs := NewFlagSet()
	fs.Trip("mint", "Maintenance window", 50)

	defer func() {
		if r := recover(); r == nil {
			t.Fatal("expected RequireActive to panic when flag is tripped")
		}
	}()

	fs.RequireActive("mint")
}
