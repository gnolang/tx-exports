package nubiacheck1

import (
	"strings"
	"testing"
)

// A test that calls a crossing function takes cur realm and calls through
// cross(cur).
func TestIncrCounts(cur realm, t *testing.T) {
	before := Count()
	if got := Incr(cross(cur)); got != before+1 {
		t.Fatalf("Incr returned %d, want %d", got, before+1)
	}
	if Count() != before+1 {
		t.Fatalf("Count is %d, want %d", Count(), before+1)
	}
}

func TestRenderShowsTheCount(t *testing.T) {
	if !strings.HasPrefix(Render(""), "nubiacheck1 count: ") {
		t.Fatalf("unexpected Render output: %q", Render(""))
	}
}
