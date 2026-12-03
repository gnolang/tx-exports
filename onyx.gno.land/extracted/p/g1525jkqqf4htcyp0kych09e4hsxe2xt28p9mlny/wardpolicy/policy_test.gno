package wardpolicy

import "testing"

func TestValidatePolicy(t *testing.T) {
	valid := Policy{
		MaxPerAction:   500000,
		MaxPerEpoch:    2000000,
		EpochBlocks:    100,
		AllowedTargets: "gno.land/r/demo/,gno.land/r/g1abc/app",
	}
	if err := ValidatePolicy(valid); err != nil {
		t.Fatalf("expected valid policy, got error: %v", err)
	}

	cases := []struct {
		name string
		p    Policy
	}{
		{"negative maxPerAction", Policy{MaxPerAction: -1, MaxPerEpoch: 10, EpochBlocks: 10, AllowedTargets: "*"}},
		{"negative maxPerEpoch", Policy{MaxPerAction: 0, MaxPerEpoch: -1, EpochBlocks: 10, AllowedTargets: "*"}},
		{"zero epochBlocks", Policy{MaxPerAction: 10, MaxPerEpoch: 10, EpochBlocks: 0, AllowedTargets: "*"}},
		{"perAction exceeds perEpoch", Policy{MaxPerAction: 50, MaxPerEpoch: 40, EpochBlocks: 10, AllowedTargets: "*"}},
		{"empty targets", Policy{MaxPerAction: 10, MaxPerEpoch: 40, EpochBlocks: 10, AllowedTargets: "   "}},
		{"blank entry in csv", Policy{MaxPerAction: 10, MaxPerEpoch: 40, EpochBlocks: 10, AllowedTargets: "gno.land/r/a/, "}},
		{"whitespace in entry", Policy{MaxPerAction: 10, MaxPerEpoch: 40, EpochBlocks: 10, AllowedTargets: "gno.land/r/bad path"}},
	}
	for _, tc := range cases {
		if err := ValidatePolicy(tc.p); err == nil {
			t.Errorf("%s: expected error, got nil", tc.name)
		}
	}
}

func TestTargetAllowed(t *testing.T) {
	if !TargetAllowed("*", "gno.land/r/anything/v1") {
		t.Fatal("wildcard should allow valid target")
	}
	if TargetAllowed("*", "") {
		t.Fatal("wildcard must reject empty target")
	}
	if TargetAllowed("*", "gno.land/r/bad space") {
		t.Fatal("wildcard must reject whitespace in target")
	}

	allow := "gno.land/r/demo/, gno.land/r/g1owner/vault"
	if !TargetAllowed(allow, "gno.land/r/demo/boards") {
		t.Fatal("prefix match should be allowed")
	}
	if !TargetAllowed(allow, "gno.land/r/g1owner/vault") {
		t.Fatal("exact match should be allowed")
	}
	if TargetAllowed(allow, "gno.land/r/evil/drain") {
		t.Fatal("unlisted target must be denied")
	}
}

func TestValidateDigest(t *testing.T) {
	good := "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
	if err := ValidateDigest(good); err != nil {
		t.Fatalf("expected valid digest, got %v", err)
	}
	badCases := []string{
		"",
		"e3b0c442",
		"E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855",
		"g3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
	}
	for _, bad := range badCases {
		if err := ValidateDigest(bad); err == nil {
			t.Errorf("digest %q should have failed validation", bad)
		}
	}
}

func TestEvaluateSpendAndEpochRollover(t *testing.T) {
	p := Policy{
		MaxPerAction:   500000,
		MaxPerEpoch:    800000,
		EpochBlocks:    50,
		AllowedTargets: "gno.land/r/demo/",
	}
	snap := BudgetSnapshot{EpochStartHeight: 100, EpochSpent: 0}

	// First action spends 500,000 ugnot at height 110.
	snap, err := EvaluateSpend(p, snap, 110, 500000, "gno.land/r/demo/market")
	if err != nil {
		t.Fatalf("unexpected error on action 1: %v", err)
	}
	if snap.EpochSpent != 500000 || snap.EpochStartHeight != 100 {
		t.Fatalf("unexpected snapshot after action 1: %+v", snap)
	}
	if rem := RemainingEpochBudget(p, snap, 120); rem != 300000 {
		t.Fatalf("RemainingEpochBudget = %d, want 300000", rem)
	}

	// Exceeding per-action cap fails.
	if _, err := EvaluateSpend(p, snap, 120, 500001, "gno.land/r/demo/market"); err == nil {
		t.Fatal("expected error when spend exceeds MaxPerAction")
	}

	// Exceeding remaining epoch budget fails (300,000 left, trying 400,000).
	if _, err := EvaluateSpend(p, snap, 120, 400000, "gno.land/r/demo/market"); err == nil {
		t.Fatal("expected error when spend exceeds remaining epoch budget")
	}

	// Disallowed target fails even for zero-spend actions.
	if _, err := EvaluateSpend(p, snap, 120, 0, "gno.land/r/other/foo"); err == nil {
		t.Fatal("expected error for disallowed target")
	}

	// Zero-spend action to allowed target succeeds without altering spend.
	snap2, err := EvaluateSpend(p, snap, 120, 0, "gno.land/r/demo/market")
	if err != nil {
		t.Fatalf("zero-spend action failed: %v", err)
	}
	if snap2.EpochSpent != 500000 {
		t.Fatalf("EpochSpent changed on zero-spend: %d", snap2.EpochSpent)
	}

	// At height 150 (100 + 50), epoch rolls over and full 800,000 is available again.
	if rem := RemainingEpochBudget(p, snap, 150); rem != 800000 {
		t.Fatalf("RemainingEpochBudget after rollover = %d, want 800000", rem)
	}
	snap3, err := EvaluateSpend(p, snap, 150, 500000, "gno.land/r/demo/market")
	if err != nil {
		t.Fatalf("action after rollover failed: %v", err)
	}
	if snap3.EpochStartHeight != 150 || snap3.EpochSpent != 500000 {
		t.Fatalf("unexpected snapshot after rollover: %+v", snap3)
	}
}

func TestFormatAndShortHelpers(t *testing.T) {
	if got := FormatGNOT(0); got != "0.000000 GNOT" {
		t.Fatalf("FormatGNOT(0) = %q", got)
	}
	if got := FormatGNOT(1500000); got != "1.500000 GNOT" {
		t.Fatalf("FormatGNOT(1500000) = %q", got)
	}
	if got := FormatGNOT(42); got != "0.000042 GNOT" {
		t.Fatalf("FormatGNOT(42) = %q", got)
	}
	h := "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
	if got := ShortHash(h); got != "e3b0c44298...52b855" {
		t.Fatalf("ShortHash = %q", got)
	}
	a := "g1525jkqqf4htcyp0kych09e4hsxe2xt28p9mlny"
	if got := ShortAddr(a); got != "g1525jkqqf...p9mlny" {
		t.Fatalf("ShortAddr = %q", got)
	}
}
