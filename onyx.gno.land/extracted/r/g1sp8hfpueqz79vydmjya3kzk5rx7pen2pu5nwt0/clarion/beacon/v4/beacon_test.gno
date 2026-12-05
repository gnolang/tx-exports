package beacon

import (
	"strconv"
	"testing"
)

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

// TestGetRequestRoundTrip is new in v4: GetRequest is the getter the
// Proof Room's client-side verifier reads first (CommitBlock,
// FulfillBlock, ConsumerPkg) before it can even attempt to recompute
// anything, so its Result field must agree with GetRandomness exactly —
// two different getters describing one fact, not two sources of truth.
func TestGetRequestRoundTrip(cur realm, t *testing.T) {
	id, fulfillAt := Request(cross(cur))
	testing.SkipHeights(delayBlocks)
	Fulfill(cross(cur), id)

	record, ok := GetRequest(id)
	if !ok {
		t.Fatal("expected GetRequest to find the request")
	}
	wantFulfillBlock := strconv.FormatInt(fulfillAt, 10)
	if !strings_Contains(record, "|"+wantFulfillBlock+"|") {
		t.Fatalf("GetRequest record %q does not contain fulfillBlock %q", record, wantFulfillBlock)
	}
	if !strings_Contains(record, "|fulfilled|") {
		t.Fatalf("GetRequest record %q does not report status fulfilled", record)
	}

	result, ok := GetRandomness(id)
	if !ok {
		t.Fatal("expected GetRandomness to agree the request is fulfilled")
	}
	wantHex := toHex(result[:])
	if !strings_HasSuffix(record, "|"+wantHex) {
		t.Fatalf("GetRequest record %q does not end with resultHex %q", record, wantHex)
	}
}

// strings_Contains/strings_HasSuffix are tiny local helpers, not the
// strings package: the same avoid-an-unconfirmed-stdlib-call caution as
// toHex in beacon.gno, kept test-local since nothing in the realm itself
// needs substring search.
func strings_Contains(s, sub string) bool {
	if len(sub) == 0 {
		return true
	}
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

func strings_HasSuffix(s, suffix string) bool {
	return len(s) >= len(suffix) && s[len(s)-len(suffix):] == suffix
}

func TestGetRequestUnknownID(t *testing.T) {
	_, ok := GetRequest(999999)
	if ok {
		t.Fatal("expected ok=false for an unknown request id")
	}
}
