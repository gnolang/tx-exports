package ocap

import "testing"

func validParent() Caveat {
	return Caveat{
		MaxPerTx:       100_000,
		BucketCapacity: 500_000,
		RefillPerSec:   1_000,
		TotalAllowance: 2_000_000,
		TargetRealm:    Wildcard,
		AllowedFuncs:   Wildcard,
		ExpiresAtUnix:  2_000_000_000,
		MaxDepth:       3,
	}
}

func TestNormalizeFuncsCSV(t *testing.T) {
	got, err := NormalizeFuncsCSV(" PayTask , ExecuteTransfer , PayTask ")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if got != "ExecuteTransfer,PayTask" {
		t.Fatalf("expected sorted deduplicated CSV, got %q", got)
	}

	got, err = NormalizeFuncsCSV(" * ")
	if err != nil || got != "*" {
		t.Fatalf("expected wildcard '*', got %q err=%v", got, err)
	}

	badInputs := []string{
		"",
		"   ",
		",,,",
		"*,PayTask",
		"123Invalid",
		"Bad-Name",
		"Inject<script>",
	}
	for _, in := range badInputs {
		if _, err := NormalizeFuncsCSV(in); err == nil {
			t.Errorf("expected error for invalid input %q", in)
		}
	}
}

func TestCaveatValidate(t *testing.T) {
	p := validParent()
	if err := p.Validate(); err != nil {
		t.Fatalf("valid caveat failed: %v", err)
	}

	// MaxPerTx > BucketCapacity
	bad := p
	bad.MaxPerTx = 600_000
	if err := bad.Validate(); err == nil {
		t.Error("expected error when maxPerTx > bucketCapacity")
	}

	// BucketCapacity > TotalAllowance
	bad = p
	bad.BucketCapacity = 3_000_000
	if err := bad.Validate(); err == nil {
		t.Error("expected error when bucketCapacity > totalAllowance")
	}

	// Negative RefillPerSec
	bad = p
	bad.RefillPerSec = -1
	if err := bad.Validate(); err == nil {
		t.Error("expected error for negative refillPerSec")
	}

	// MaxDepth > MaxDelegationDepth
	bad = p
	bad.MaxDepth = MaxDelegationDepth + 1
	if err := bad.Validate(); err == nil {
		t.Error("expected error for excessive maxDepth")
	}

	// Bad TargetRealm
	bad = p
	bad.TargetRealm = "https://evil.example/r/foo"
	if err := bad.Validate(); err == nil {
		t.Error("expected error for non-realm targetRealm")
	}

	// Unnormalized AllowedFuncs
	bad = p
	bad.AllowedFuncs = "B,A"
	if err := bad.Validate(); err == nil {
		t.Error("expected error for unsorted allowedFuncs")
	}
}

func TestCheckAttenuationValidNarrowing(t *testing.T) {
	parent := validParent()
	child := Caveat{
		MaxPerTx:       50_000,
		BucketCapacity: 200_000,
		RefillPerSec:   500,
		TotalAllowance: 1_000_000,
		TargetRealm:    "gno.land/r/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ward_bounty",
		AllowedFuncs:   "PayTask",
		ExpiresAtUnix:  1_900_000_000,
		MaxDepth:       2,
	}
	if err := CheckAttenuation(parent, child); err != nil {
		t.Fatalf("valid narrowing rejected: %v", err)
	}

	// Level 3 leaf narrowing from child
	grandchild := Caveat{
		MaxPerTx:       10_000,
		BucketCapacity: 50_000,
		RefillPerSec:   0, // static burst budget
		TotalAllowance: 100_000,
		TargetRealm:    "gno.land/r/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ward_bounty",
		AllowedFuncs:   "PayTask",
		ExpiresAtUnix:  1_800_000_000,
		MaxDepth:       0,
	}
	if err := CheckAttenuation(child, grandchild); err != nil {
		t.Fatalf("valid grandchild narrowing rejected: %v", err)
	}
}

func TestCheckAttenuationBlocksEveryEscalationVector(t *testing.T) {
	parent := Caveat{
		MaxPerTx:       100_000,
		BucketCapacity: 300_000,
		RefillPerSec:   1_000,
		TotalAllowance: 1_000_000,
		TargetRealm:    "gno.land/r/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ward_bounty",
		AllowedFuncs:   "ExecuteTransfer,PayTask",
		ExpiresAtUnix:  2_000_000_000,
		MaxDepth:       2,
	}

	baseChild := Caveat{
		MaxPerTx:       100_000,
		BucketCapacity: 300_000,
		RefillPerSec:   1_000,
		TotalAllowance: 1_000_000,
		TargetRealm:    "gno.land/r/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ward_bounty",
		AllowedFuncs:   "PayTask",
		ExpiresAtUnix:  2_000_000_000,
		MaxDepth:       1,
	}

	if err := CheckAttenuation(parent, baseChild); err != nil {
		t.Fatalf("baseChild should be valid: %v", err)
	}

	cases := []struct {
		name   string
		mutate func(*Caveat)
	}{
		{"escalate MaxPerTx", func(c *Caveat) { c.MaxPerTx = 100_001 }},
		{"escalate BucketCapacity", func(c *Caveat) { c.BucketCapacity = 300_001 }},
		{"escalate RefillPerSec", func(c *Caveat) { c.RefillPerSec = 1_001 }},
		{"escalate TotalAllowance", func(c *Caveat) { c.TotalAllowance = 1_000_001 }},
		{"widen TargetRealm to wildcard", func(c *Caveat) { c.TargetRealm = Wildcard }},
		{"switch TargetRealm to native", func(c *Caveat) { c.TargetRealm = "" }},
		{"switch TargetRealm to foreign realm", func(c *Caveat) { c.TargetRealm = "gno.land/r/attacker/evil" }},
		{"widen AllowedFuncs to wildcard", func(c *Caveat) { c.AllowedFuncs = Wildcard }},
		{"inject unauthorized func", func(c *Caveat) { c.AllowedFuncs = "DrainAll,PayTask" }},
		{"extend ExpiresAtUnix", func(c *Caveat) { c.ExpiresAtUnix = 2_000_000_001 }},
		{"remove finite expiry (0)", func(c *Caveat) { c.ExpiresAtUnix = 0 }},
		{"same MaxDepth (not strictly decreasing)", func(c *Caveat) { c.MaxDepth = 2 }},
		{"higher MaxDepth", func(c *Caveat) { c.MaxDepth = 3 }},
	}

	for _, tc := range cases {
		attempt := baseChild
		tc.mutate(&attempt)
		if err := CheckAttenuation(parent, attempt); err == nil {
			t.Errorf("SECURITY FAILURE: escalation vector %q was NOT blocked", tc.name)
		}
	}

	// Native-only parent cannot widen to external realm
	nativeParent := parent
	nativeParent.TargetRealm = ""
	extChild := baseChild
	if err := CheckAttenuation(nativeParent, extChild); err == nil {
		t.Error("SECURITY FAILURE: native-only parent allowed external targetRealm child")
	}

	// Leaf parent (MaxDepth == 0) cannot sub-delegate at all
	leafParent := parent
	leafParent.MaxDepth = 0
	leafChild := baseChild
	leafChild.MaxDepth = 0
	if err := CheckAttenuation(leafParent, leafChild); err == nil {
		t.Error("SECURITY FAILURE: leaf capability (maxDepth == 0) allowed sub-delegation")
	}
}

func TestTokenBucketDeterministicAndOverflowSafe(t *testing.T) {
	b := NewTokenBucket(100_000, 1_000, 1000)

	// Consume 60k at t=1000 -> 40k left
	ok, deficit := b.TryConsume(60_000, 1000)
	if !ok || deficit != 0 || b.Tokens != 40_000 {
		t.Fatalf("expected ok consume, got ok=%v deficit=%d tokens=%d", ok, deficit, b.Tokens)
	}

	// Attempt 50k immediately -> blocked, deficit=10k, tokens unchanged
	ok, deficit = b.TryConsume(50_000, 1000)
	if ok || deficit != 10_000 || b.Tokens != 40_000 {
		t.Fatalf("expected blocked with deficit 10000, got ok=%v deficit=%d tokens=%d", ok, deficit, b.Tokens)
	}

	// Seconds until 50k available should be 10s
	if wait := b.SecondsUntilAvailable(50_000, 1000); wait != 10 {
		t.Fatalf("expected 10s wait, got %d", wait)
	}

	// Time rewind defense: t=900 (< LastRefillUnix=1000) must not lose or add tokens
	if rem := b.Remaining(900); rem != 40_000 {
		t.Fatalf("time rewind mutated remaining tokens: %d", rem)
	}
	b.Refill(900)
	if b.Tokens != 40_000 || b.LastRefillUnix != 1000 {
		t.Fatalf("time rewind mutated bucket state: %+v", b)
	}

	// Advance 10s -> +10k -> 50k available -> consume succeeds
	ok, deficit = b.TryConsume(50_000, 1010)
	if !ok || deficit != 0 || b.Tokens != 0 {
		t.Fatalf("expected refilled consume to succeed, got ok=%v deficit=%d tokens=%d", ok, deficit, b.Tokens)
	}

	// Utilization at 0 remaining should be 10000 bps (100%)
	if bps := b.UtilizationBps(1010); bps != 10000 {
		t.Fatalf("expected 10000 bps, got %d", bps)
	}

	// Massive time jump (int64 overflow stress test) must saturate cleanly to Capacity
	hugeBucket := NewTokenBucket(maxInt64/2, maxInt64/4, 1)
	hugeBucket.Tokens = 0
	if rem := hugeBucket.Remaining(maxInt64 - 10); rem != hugeBucket.Capacity {
		t.Fatalf("overflow check failed: expected %d, got %d", hugeBucket.Capacity, rem)
	}
	// Huge bucket UtilizationBps overflow check
	hugeBucket.Tokens = hugeBucket.Capacity / 2
	bps := hugeBucket.UtilizationBps(1)
	if bps < 4999 || bps > 5001 {
		t.Fatalf("expected ~5000 bps on huge bucket, got %d", bps)
	}

	// Static bucket (RefillPerSec == 0) never refills
	static := NewTokenBucket(10_000, 0, 100)
	ok, _ = static.TryConsume(10_000, 100)
	if !ok {
		t.Fatal("static bucket initial consume failed")
	}
	if wait := static.SecondsUntilAvailable(1, 999999); wait != -1 {
		t.Fatalf("expected -1 impossible wait on exhausted static bucket, got %d", wait)
	}
}
