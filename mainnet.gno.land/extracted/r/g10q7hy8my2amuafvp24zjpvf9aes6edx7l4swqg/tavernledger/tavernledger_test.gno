package tavernledger

import "testing"

func TestSignAndServe(cur realm, t *testing.T) {
	if Sign(cross(cur), "alice", "great ale") < 2 {
		t.Fatalf("expected guest count >= 2")
	}
	if Serve(cross(cur)) != 1 {
		t.Fatalf("expected 1 round")
	}
	if Render("") == "" {
		t.Fatalf("empty render")
	}
}
