package hello

import "testing"

func TestInc(cur realm, t *testing.T) {
	counter = 0
	if v := Inc(cross(cur)); v != 1 {
		t.Fatalf("got %d", v)
	}
	if Render("") != "# hello probe\n\ncounter = 1" {
		t.Fatalf("render %q", Render(""))
	}
}
