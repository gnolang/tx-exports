package alpha

import (
	"strings"
	"testing"
)

func TestRenderHasFooter(t *testing.T) {
	got := Render("")
	if !strings.Contains(got, "**PulseLoop**") {
		t.Fatalf("footer missing: %s", got)
	}
}
