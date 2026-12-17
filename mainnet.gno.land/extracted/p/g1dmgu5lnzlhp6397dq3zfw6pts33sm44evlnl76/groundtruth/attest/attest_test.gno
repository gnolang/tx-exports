package attest

import (
	"encoding/hex"
	"math"
	"testing"
)

func TestSlotKeySeparatesFields(t *testing.T) {
	a := Slot{SensorID: "x:y", Witness: "z", Height: 10}
	b := Slot{SensorID: "x", Witness: "y:z", Height: 10}
	if a.Key() == b.Key() {
		t.Fatal("delimiter collision in slot keys")
	}

	c := Slot{SensorID: "ab", Witness: "c", Height: 10}
	d := Slot{SensorID: "a", Witness: "bc", Height: 10}
	if c.Key() == d.Key() {
		t.Fatal("length-prefix collision in slot keys")
	}
}

func TestEquivocation(t *testing.T) {
	original := Reading{SensorID: "cold-1", Witness: "g1alpha", Height: 99, ValueMilli: 4250, Nonce: 1}
	replay := original
	if IsEquivocation(original, replay) {
		t.Fatal("identical replay must not be equivocation")
	}
	conflicting := original
	conflicting.ValueMilli = 18900
	if !IsEquivocation(original, conflicting) {
		t.Fatal("value flip in same slot must be equivocation")
	}
	nonceFlip := original
	nonceFlip.Nonce = 2
	if !IsEquivocation(original, nonceFlip) {
		t.Fatal("nonce flip in same slot must be equivocation")
	}
	otherWitness := conflicting
	otherWitness.Witness = "g1beta"
	if IsEquivocation(original, otherWitness) {
		t.Fatal("a different witness occupies a different slot")
	}
}

func TestDigestBindsAllFieldsAndIsStable(t *testing.T) {
	base := Reading{SensorID: "s1", Witness: "w1", Height: 100, ValueMilli: 3500, Nonce: 1}
	if base.Digest() != base.Digest() {
		t.Fatal("digest must be deterministic")
	}

	mSensor := base
	mSensor.SensorID = "s2"
	if base.Digest() == mSensor.Digest() {
		t.Fatal("digest did not bind SensorID")
	}

	mWitness := base
	mWitness.Witness = "w2"
	if base.Digest() == mWitness.Digest() {
		t.Fatal("digest did not bind Witness")
	}

	mHeight := base
	mHeight.Height++
	if base.Digest() == mHeight.Digest() {
		t.Fatal("digest did not bind Height")
	}

	mVal := base
	mVal.ValueMilli++
	if base.Digest() == mVal.Digest() {
		t.Fatal("digest did not bind ValueMilli")
	}

	mNonce := base
	mNonce.Nonce++
	if base.Digest() == mNonce.Digest() {
		t.Fatal("digest did not bind Nonce")
	}
}

func TestDigestCanonicalVector(t *testing.T) {
	r := Reading{SensorID: "s", Witness: "w", Height: 1, ValueMilli: 4250, Nonce: 1}
	d := r.Digest()
	got := hex.EncodeToString(d[:4])
	// Pinned canonical SHA-256 prefix for off-chain verifiers.
	if got != "03c25a2c" {
		t.Fatalf("canonical digest prefix mismatch: got %s, want 03c25a2c", got)
	}
}

func TestMedianInt64Matrix(t *testing.T) {
	if got, ok := MedianInt64([]int64{4100, 4800, 4200}); !ok || got != 4200 {
		t.Fatalf("odd median: got %d, ok=%v", got, ok)
	}
	if got, ok := MedianInt64([]int64{4000, 5000, 4200, 4600}); !ok || got != 4200 {
		t.Fatalf("even lower median: got %d, ok=%v", got, ok)
	}
	if got, ok := MedianInt64([]int64{4200}); !ok || got != 4200 {
		t.Fatalf("single median: got %d, ok=%v", got, ok)
	}
	if _, ok := MedianInt64(nil); ok {
		t.Fatal("empty input should be rejected")
	}
	tooMany := make([]int64, MaxWitnesses+1)
	if _, ok := MedianInt64(tooMany); ok {
		t.Fatal("input over the bound should be rejected")
	}
	if got, ok := MedianInt64([]int64{4200, 4300, 18900}); !ok || got != 4300 {
		t.Fatalf("one liar moved median: got %d, ok=%v", got, ok)
	}
	if got, ok := MedianInt64([]int64{math.MinInt64, math.MaxInt64}); !ok || got != math.MinInt64 {
		t.Fatalf("extreme int64 median: got %d, ok=%v", got, ok)
	}
}

func TestBatchRootAndExcursionsMatrix(t *testing.T) {
	if _, ok := BatchRoot(nil); ok {
		t.Fatal("empty batch should be rejected")
	}
	d1 := Reading{SensorID: "s1", Witness: "w1", Height: 10, ValueMilli: 4000, Nonce: 1}.Digest()
	d2 := Reading{SensorID: "s1", Witness: "w1", Height: 11, ValueMilli: 4500, Nonce: 2}.Digest()
	d3 := Reading{SensorID: "s1", Witness: "w1", Height: 12, ValueMilli: 9100, Nonce: 3}.Digest()

	r1, ok := BatchRoot([][32]byte{d1, d2, d3})
	if !ok {
		t.Fatal("expected valid 3-leaf batch root")
	}
	r2, ok := BatchRoot([][32]byte{d1, d2, d3})
	if !ok || r1 != r2 {
		t.Fatal("batch root must be deterministic")
	}

	// Boundary values (2000 and 8000) are compliant; 1999 and 8001 are excursions.
	if got := CountExcursions([]int64{2000, 8000}, 2000, 8000); got != 0 {
		t.Fatalf("boundary values must be compliant, got %d", got)
	}
	if got := CountExcursions([]int64{1999, 8001}, 2000, 8000); got != 2 {
		t.Fatalf("just-outside values must be excursions, got %d", got)
	}
	if got := CountExcursions(nil, 2000, 8000); got != 0 {
		t.Fatalf("empty excursions must be 0, got %d", got)
	}
}

func TestValidHeight(t *testing.T) {
	if ValidHeight(0, 100, 64) {
		t.Fatal("height 0 must be invalid")
	}
	if ValidHeight(101, 100, 64) {
		t.Fatal("future height must be invalid")
	}
	if ValidHeight(35, 100, 64) {
		t.Fatal("stale height below now-64 must be invalid")
	}
	if !ValidHeight(36, 100, 64) || !ValidHeight(100, 100, 64) {
		t.Fatal("boundary heights 36 and 100 must be valid")
	}
}
