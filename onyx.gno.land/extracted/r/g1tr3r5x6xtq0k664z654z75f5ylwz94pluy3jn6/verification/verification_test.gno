package verification

import "testing"

func TestPrecisionSample(t *testing.T) {
	const want int64 = 9007199254740993
	if got := PrecisionSample(); got != want {
		t.Fatalf("PrecisionSample() = %d, want %d", got, want)
	}
}
