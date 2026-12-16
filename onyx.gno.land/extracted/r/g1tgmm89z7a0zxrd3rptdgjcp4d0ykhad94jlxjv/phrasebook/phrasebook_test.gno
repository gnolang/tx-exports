package phrasebook

import (
	"strings"
	"testing"
)

func TestLookup(t *testing.T) {
	got := Lookup("canary.gno:38:11: assignment mismatch: 2 variables but checks.Get returns 1 value (code=gnoTypeCheckError)")
	if !strings.Contains(got, "avl-get-one-value") {
		t.Fatalf("no match: %s", got)
	}
	got = Lookup(`package name "probe" does not match path element "probe1"`)
	if !strings.Contains(got, "pkg-name-path") {
		t.Fatalf("no match: %s", got)
	}
	if Lookup("something unrelated") != "No match yet." {
		t.Fatal("false match")
	}
}
