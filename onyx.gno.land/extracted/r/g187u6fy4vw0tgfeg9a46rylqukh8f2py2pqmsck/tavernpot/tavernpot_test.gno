package tavernpot

import (
	"strings"
	"testing"
)

func TestCreateAndRender(cur realm, t *testing.T) {
	id := CreatePot(cross(cur), "Save the tavern", 1000000, 7)
	if id < 1 {
		t.Fatalf("bad id %d", id)
	}
	out := Render("")
	if !strings.Contains(out, "Save the tavern") {
		t.Fatalf("render missing pot: %s", out)
	}
	if !strings.Contains(out, "0 / 1000000 ugnot") {
		t.Fatalf("render missing raised/goal: %s", out)
	}
}
