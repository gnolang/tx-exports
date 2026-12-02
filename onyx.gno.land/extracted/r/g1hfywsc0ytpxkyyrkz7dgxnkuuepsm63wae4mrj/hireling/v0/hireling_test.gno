package hireling

import "testing"

func TestCompiles(t *testing.T) {
	if IsTrusted(address(""), 1) || Render("") == "" {
		t.Fatal("unexpected stub state")
	}
}
