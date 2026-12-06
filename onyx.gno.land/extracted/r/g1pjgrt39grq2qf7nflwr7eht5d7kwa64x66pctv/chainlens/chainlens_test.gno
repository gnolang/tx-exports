package chainlens

import (
	"strings"
	"testing"
)

func TestRender(t *testing.T) {
	if !strings.HasPrefix(Render(""), "# ChainLens\n") {
		t.Fatal("expected the ChainLens overview")
	}
	if Render("version") != Version() {
		t.Fatal("the rendered version must match Version")
	}
}
