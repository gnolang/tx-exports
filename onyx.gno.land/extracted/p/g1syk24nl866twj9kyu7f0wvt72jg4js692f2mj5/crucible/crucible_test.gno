package crucible

import (
	"strings"
	"testing"
)

func TestRNGDeterminism(t *testing.T) {
	r1 := NewRNG(1337)
	r2 := NewRNG(1337)
	for i := 0; i < 50; i++ {
		if r1.NextUint64() != r2.NextUint64() {
			t.Fatalf("SplitMix64 diverged at step %d", i)
		}
	}
}

func TestForAllInt64FindsAndShrinksCounterexample(t *testing.T) {
	// Property fails for any v >= 42.
	res := ForAllInt64("lt-42", 77, 200, 0, 100000, func(v int64) (bool, string) {
		if v >= 42 {
			return false, "exceeded threshold 42"
		}
		return true, ""
	})
	if res.Passed {
		t.Fatalf("expected property to fail")
	}
	if res.ShrunkWitness != "42" {
		t.Fatalf("expected shrunk witness 42, got %s (original=%s, steps=%d)", res.ShrunkWitness, res.OriginalWitness, res.ShrinkSteps)
	}
}

func TestForAllInt64CatchesPanic(t *testing.T) {
	res := ForAllInt64("no-div-zero", 99, 50, -10, 10, func(v int64) (bool, string) {
		_ = 100 / v
		return true, ""
	})
	if res.Passed {
		t.Fatalf("expected divide-by-zero panic to fail property")
	}
	if !strings.HasPrefix(res.Reason, "panic:") {
		t.Fatalf("expected panic reason, got %q", res.Reason)
	}
	if res.ShrunkWitness != "0" {
		t.Fatalf("expected shrunk witness 0, got %s", res.ShrunkWitness)
	}
}

func TestForAllStringShrinksToMinimalNeedle(t *testing.T) {
	res := ForAllString("no-slash", 12345, 200, 0, 24, func(s string) (bool, string) {
		if strings.Contains(s, "/") {
			return false, "forbidden slash"
		}
		return true, ""
	})
	if res.Passed {
		t.Fatalf("expected string property to fail")
	}
	if res.ShrunkWitness != "/" {
		t.Fatalf("expected shrunk witness '/', got %q (orig=%q)", res.ShrunkWitness, res.OriginalWitness)
	}
}

func TestStatefulCampaignShrinksExploitSequence(t *testing.T) {
	// Simulated buggy ledger: negative withdraw inflates total balance above deposits!
	var deposited int64
	var vaultBalance int64

	res := RunCampaign(CampaignConfig{
		SuiteName: "buggy-ledger",
		Seed:      2026,
		Sequences: 60,
		MaxSteps:  15,
		Reset: func() {
			deposited = 0
			vaultBalance = 0
		},
		Actions: []ActionSpec{
			{
				Name: "Deposit",
				Gen: func(r *RNG) ActionOp {
					return ActionOp{ActorIdx: r.Intn(3), Arg1: r.Int64Range(1, 500)}
				},
				Apply: func(op ActionOp) string {
					deposited += op.Arg1
					vaultBalance += op.Arg1
					return ""
				},
			},
			{
				Name: "WithdrawBuggy",
				Gen: func(r *RNG) ActionOp {
					return ActionOp{ActorIdx: r.Intn(3), Arg1: r.Int64Range(-100, 500)}
				},
				Apply: func(op ActionOp) string {
					// Bug: forgets to reject negative withdrawal amounts!
					if op.Arg1 <= vaultBalance {
						vaultBalance -= op.Arg1
					}
					return ""
				},
			},
		},
		Invariants: []InvariantSpec{
			{
				Name: "solvency",
				Check: func() (bool, string) {
					if vaultBalance > deposited {
						return false, "vault balance exceeded total deposited"
					}
					return true, ""
				},
			},
		},
	})

	if res.Passed {
		t.Fatalf("expected stateful campaign to break solvency invariant")
	}
	if res.ViolatedName != "solvency" {
		t.Fatalf("expected violated invariant 'solvency', got %q", res.ViolatedName)
	}
	if len(res.ShrunkTrace) != 1 {
		t.Fatalf("expected 1-step minimal exploit after shrinking, got %d steps: %s", len(res.ShrunkTrace), FormatTrace(res.ShrunkTrace))
	}
	if res.ShrunkTrace[0].Name != "WithdrawBuggy" || res.ShrunkTrace[0].Arg1 != -1 {
		t.Fatalf("expected shrunk op WithdrawBuggy(arg1=-1), got %s", res.ShrunkTrace[0].Format())
	}
	if len(res.Digest) != 64 {
		t.Fatalf("expected 64-char SHA-256 digest, got %q", res.Digest)
	}
}
