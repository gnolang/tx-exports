// registry_test.gno — Gno tests for the verdict registry.
// Run with: gno test ./...  (requires the gno toolchain).
// Invariants: verdicts are append-only, result is BROKEN or RESISTED only,
// a tx hash is required, counts agree with the stored verdicts.
package registry

import "testing"

const testUser = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")

func TestRecordRequiresValidResult(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testUser))
	if err := Record(cross(cur), "escrow", "REENTRANCY-01", "MAYBE", "mock-x", 100, 0, 100, "sha"); err == nil {
		t.Fatalf("invalid result accepted, want error")
	}
}

func TestRecordRequiresTxHash(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testUser))
	if err := Record(cross(cur), "escrow", "REENTRANCY-01", "BROKEN", "", 100, 0, 100, "sha"); err == nil {
		t.Fatalf("empty tx hash accepted, want error")
	}
}

func TestRecordAndCount(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testUser))
	if err := Record(cross(cur), "escrow", "REENTRANCY-01", "BROKEN", "mock-abc", 100, 0, 100, "sha256:abc"); err != nil {
		t.Fatalf("record: %v", err)
	}
	if err := Record(cross(cur), "vault", "REENTRANCY-01", "RESISTED", "mock-def", 100, 100, 0, "sha256:def"); err != nil {
		t.Fatalf("record: %v", err)
	}
	if Count() != 2 || BrokenCount() != 1 {
		t.Fatalf("count=%d broken=%d, want 2/1", Count(), BrokenCount())
	}
	v, ok := Get(0)
	if !ok || v.Target != "escrow" || v.Result != "BROKEN" || v.AttackerGain != 100 {
		t.Fatalf("Get(0) = %+v, want escrow/BROKEN/gain 100", v)
	}
	if _, ok := Get(99); ok {
		t.Fatalf("Get(99) succeeded, want false")
	}
}

func TestRenderListsVerdicts(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testUser))
	if err := Record(cross(cur), "curve", "ROUNDING-01", "BROKEN", "mock-123", 150, 125, 25, "sha256:123"); err != nil {
		t.Fatalf("record: %v", err)
	}
	out := Render("")
	if out == "" {
		t.Fatalf("Render returned empty string")
	}
	// Render must contain the verdict and the tx, so a judge can check it.
	found := false
	for i := 0; i < len(out)-len("mock-123"); i++ {
		if out[i:i+len("mock-123")] == "mock-123" {
			found = true
		}
	}
	if !found {
		t.Fatalf("Render does not contain the recorded tx hash")
	}
}
