package tavernboard

import "testing"

func TestCompiles(t *testing.T) {
	if MinScore != 50 {
		t.Fatal("MinScore must be 50")
	}
}
