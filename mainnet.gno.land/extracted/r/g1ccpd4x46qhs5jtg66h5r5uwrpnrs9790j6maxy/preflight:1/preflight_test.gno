package preflight

import (
	"strings"
	"testing"
)

func TestPublish(cur realm, t *testing.T) {
	id := Publish(cross(cur), "gno.land/r/demo/app", strings.Repeat("a", 64), 0, 1)
	if !strings.Contains(Render("0"), "gno.land/r/demo/app") || id != 0 {
		t.Fatal("report not stored")
	}
}

func TestNotFound(t *testing.T) {
	if !strings.Contains(Render("99"), "not found") {
		t.Fatal("expected not found")
	}
}
