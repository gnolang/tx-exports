package sealed2

import "testing"

func TestHashAndScore(t *testing.T) {
	h := hashOf("crane", "s1")
	if len(h) != 64 || h == hashOf("crane", "s2") {
		t.Fatal("hash")
	}
	if Score("crane", "crane") != "GGGGG" {
		t.Fatal("score")
	}
	if !isLower5("crane") || isLower5("Crane") {
		t.Fatal("validate")
	}
}
