package checkpoints

import "testing"

func TestHistory(t *testing.T) {
	var history History
	if _, ok := history.At(10); ok {
		t.Fatal("empty history returned a checkpoint")
	}
	if !history.Set(10, 100) || !history.Set(20, 70) || !history.Set(20, 60) || !history.Set(40, 0) {
		t.Fatal("valid checkpoints were rejected")
	}
	if history.Set(39, 1) || history.Set(41, -1) || history.Set(0, 1) {
		t.Fatal("invalid checkpoint was accepted")
	}
	if _, ok := history.At(9); ok {
		t.Fatal("lookup before the first checkpoint succeeded")
	}
	for _, entry := range []struct{ height, want int64 }{{10, 100}, {19, 100}, {20, 60}, {39, 60}, {40, 0}, {100, 0}} {
		if value, ok := history.At(entry.height); !ok || value != entry.want {
			t.Errorf("checkpoint at %d = %d, %v; want %d", entry.height, value, ok, entry.want)
		}
	}
}
