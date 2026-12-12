package miniprobe4

import "testing"

func TestCount(t *testing.T) {
	if Count() != 0 {
		t.Fatal("expected 0")
	}
}
