// attacker_test.gno — Gno tests for the attacker library.
// Run with: gno test ./...  (requires the gno toolchain).
// These tests check the library itself (every case is named, targets are
// known, the receive hook records its attempt). Whether an attack
// BROKENs or RESISTs is judged by balances + tx hash in the registry,
// not by these unit tests.
package attacker

import "testing"

const testUser = address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")

func TestAttackLibraryHasSixCases(t *testing.T) {
	ids := map[string]bool{}
	for _, a := range Attacks {
		if a.ID == "" || a.Target == "" || a.Desc == "" {
			t.Fatalf("attack entry incomplete: %+v", a)
		}
		ids[a.ID] = true
	}
	// Six distinct attack IDs, ten target/case combinations.
	if len(ids) != 6 {
		t.Fatalf("distinct attack IDs = %d, want 6", len(ids))
	}
	if len(Attacks) != 10 {
		t.Fatalf("attack cases = %d, want 10", len(Attacks))
	}
}

func TestTargetsAreOurOwnClonesOnly(t *testing.T) {
	allowed := map[string]bool{"escrow": true, "vault": true, "curve": true}
	for _, a := range Attacks {
		if !allowed[a.Target] {
			t.Fatalf("attack %s targets %q, want only our own clones (escrow/vault/curve)", a.ID, a.Target)
		}
	}
}

func TestOnReceiveRecordsAttempt(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testUser))
	got := OnReceive(cross(cur), testUser, 50)
	if got == "" || LastResult() == "" {
		t.Fatalf("OnReceive did not record the re-entry attempt")
	}
}
