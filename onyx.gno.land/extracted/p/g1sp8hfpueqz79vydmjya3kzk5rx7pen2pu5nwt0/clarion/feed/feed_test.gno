package feed

import "testing"

func TestMedianOdd(t *testing.T) {
	got, ok := Median([]int64{300, 100, 200})
	if !ok || got != 200 {
		t.Fatalf("expected 200, got %d ok=%v", got, ok)
	}
}

func TestMedianEven(t *testing.T) {
	got, ok := Median([]int64{100, 200, 300, 400})
	if !ok || got != 250 {
		t.Fatalf("expected 250, got %d ok=%v", got, ok)
	}
}

func TestMedianEmpty(t *testing.T) {
	_, ok := Median(nil)
	if ok {
		t.Fatal("expected ok=false for empty input")
	}
}

func TestWithinDeviation(t *testing.T) {
	if !WithinDeviation(102, 100, 500) { // 2% deviation, 5% band
		t.Fatal("expected 2% deviation to pass a 5% band")
	}
	if WithinDeviation(120, 100, 500) { // 20% deviation, 5% band
		t.Fatal("expected 20% deviation to fail a 5% band")
	}
}
