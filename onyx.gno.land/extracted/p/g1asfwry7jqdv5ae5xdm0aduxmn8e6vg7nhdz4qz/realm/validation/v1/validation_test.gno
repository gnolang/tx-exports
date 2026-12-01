package validation

import "testing"

func TestBoundedPublicFields(t *testing.T) {
	if !ID("release-4") || ID("release-") || ID("a/b") {
		t.Fatal("unexpected slug validation")
	}
	if !Digest("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef") || Digest("BEEF") {
		t.Fatal("unexpected digest validation")
	}
	if !Text("Release 4", 9) || Text("Release 4", 8) || Text("newline\n", 30) {
		t.Fatal("unexpected display text validation")
	}
}
