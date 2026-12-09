package fieldproof

import (
	"strings"
	"testing"
)

var (
	alice = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	bob   = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	carol = address("g1skl80cuz8zq3lul9pgz5pc35l2pfzgxgfpsqkx")
)

func expectPanic(t *testing.T, name string, f func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s: expected panic, got none", name)
		}
	}()
	f()
}

// Happy path. Multi-user logic is exercised through the internal helpers
// with explicit caller addresses — exactly the values the crossing entry
// points pass in on-chain (cur.Previous().Address()). A final smoke test
// then runs the real crossing entry points end-to-end for the test
// harness's own caller, verifying the wrapper wiring.
func TestFieldProofFlow(cur realm, t *testing.T) {
	registerObserver(alice, "Alice", "Soil Lab")
	registerObserver(bob, "Bob", "Field Station")

	id := recordObservation(alice, "nodule_count", "Nodule count plot A", "Beijing", "42", "count", "abcdef1234567890")
	if id != 1 {
		t.Fatalf("first observation ID = %d, want 1", id)
	}
	if info := ObservationInfo(1); !strings.Contains(info, "Nodule count plot A") {
		t.Fatalf("ObservationInfo(1) missing title: %s", info)
	}

	attestObservation(bob, 1, "looks good")
	if info := ObservationInfo(1); !strings.Contains(info, "Attestations: 1") {
		t.Fatalf("ObservationInfo(1) should show 1 attestation: %s", info)
	}

	if s := Stats(); !strings.Contains(s, "Observations: 1") {
		t.Fatalf("Stats missing observation count: %s", s)
	}
	if info := ObserverInfo(carol); info != "not registered" {
		t.Fatalf("ObserverInfo(carol) = %q, want not registered", info)
	}
	if top := TopObservers(); !strings.Contains(top, "Alice") {
		t.Fatalf("TopObservers should list Alice: %s", top)
	}
	if recent := RecentObservations(); !strings.Contains(recent, "Nodule count plot A") {
		t.Fatalf("RecentObservations missing title: %s", recent)
	}

	// Crossing entry-point smoke test (harness caller registers + records).
	RegisterObserver(cross(cur), "Harness", "Test")
	id2 := RecordObservation(cross(cur), "soil_ph", "Harness pH probe", "Lab", "6.5", "pH", "12345678abcdef")
	if id2 != 2 {
		t.Fatalf("crossing observation ID = %d, want 2", id2)
	}
}

// Rule violations are checked against the internal helpers (same package),
// because a panic that crosses a realm boundary cannot be recovered by
// the caller in Gno — on-chain it simply aborts the transaction, which is
// the intended behaviour.
func TestFieldProofRules(t *testing.T) {
	expectPanic(t, "duplicate register", func() {
		registerObserver(alice, "Alice2", "Soil Lab")
	})
	expectPanic(t, "record unregistered", func() {
		recordObservation(carol, "nodule_count", "X", "R", "1", "count", "abcdef1234567890")
	})
	expectPanic(t, "invalid category", func() {
		recordObservation(alice, "weather", "X", "R", "1", "count", "abcdef1234567890")
	})
	expectPanic(t, "short data hash", func() {
		recordObservation(alice, "soil_ph", "X", "R", "1", "pH", "abc")
	})
	expectPanic(t, "attest own", func() {
		attestObservation(alice, 1, "mine")
	})
	expectPanic(t, "duplicate attest", func() {
		attestObservation(bob, 1, "again")
	})
	expectPanic(t, "attest missing observation", func() {
		attestObservation(bob, 999, "ghost")
	})
}

func TestRenderContainsTitle(cur realm, t *testing.T) {
	out := Render("")
	if !strings.Contains(out, "FieldProof") {
		t.Fatalf("Render should contain FieldProof, got: %s", out)
	}
}
