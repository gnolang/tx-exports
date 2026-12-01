package timelock

import "testing"

func TestWindowBoundaries(t *testing.T) {
	window, ok := Schedule(10, 5, 3)
	if !ok || window.Opens() != 15 || window.Closes() != 18 {
		t.Fatal("unexpected execution window")
	}
	if window.Ready(14) || !window.Ready(15) || !window.Ready(17) || window.Ready(18) {
		t.Fatal("expected inclusive opening and exclusive closing")
	}
	if _, ok := Schedule(maxTimestamp-1, 2, 0); ok {
		t.Fatal("time arithmetic must reject overflow")
	}
	if (Window{}).Ready(0) {
		t.Fatal("a zero window does not permit execution")
	}
}
