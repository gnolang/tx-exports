package home

import (
	"strings"
	"testing"
)

func TestRenderIgnoresPath(t *testing.T) {
	a := Render("")
	b := Render("<script>x</script>")
	if a != b {
		t.Fatalf("Render must not depend on the path")
	}
	if !strings.Contains(a, "Noren spike") {
		t.Fatalf("missing title")
	}
}
