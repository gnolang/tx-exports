package governance

import "testing"

func TestQuorumAndAbstention(t *testing.T) {
	if !Passes(10, 3, 1, 1, 5000, 7500) {
		t.Fatal("expected quorum and approval thresholds to pass")
	}
	if Passes(10, 3, 1, 0, 5000, 7500) || Passes(10, 3, 2, 0, 5000, 7500) ||
		Passes(10, 11, 0, 0, 5000, 7500) {
		t.Fatal("expected missing quorum, insufficient approval, or excessive votes to fail")
	}
}
