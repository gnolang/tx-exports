package beacon

import "testing"

func TestRequestAndFulfill(cur realm, t *testing.T) {
	id, fulfillAt := Request(cross(cur))
	if fulfillAt <= 0 {
		t.Fatal("expected a positive fulfill height")
	}

	// No registry setup needed here: recordUsage's call into
	// registry.Record is a silent no-op for an unregistered caller (see
	// registry.gno's doc comment), so Fulfill succeeds on its own merits
	// regardless of whether this realm has been allowlisted yet.
	testing.SkipHeights(delayBlocks)

	Fulfill(cross(cur), id)

	result, ok := GetRandomness(id)
	if !ok {
		t.Fatal("expected a fulfilled result")
	}
	if result == [32]byte{} {
		t.Fatal("expected a non-zero result")
	}
}

func TestGetRandomnessUnknownRequest(t *testing.T) {
	_, ok := GetRandomness(999999)
	if ok {
		t.Fatal("expected ok=false for an unknown request id")
	}
}
