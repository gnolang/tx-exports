package migrationspecimen

import (
	"strings"
	"testing"
)

func TestSnapshotContainsSeededRows(t *testing.T) {
	s := Snapshot()
	for _, want := range []string{`"id":"alice"`, `"id":"carol"`, `"id":"w-004"`, `"treasury":"g1treasuryvault`} {
		if !strings.Contains(s, want) {
			t.Errorf("snapshot missing %s: %s", want, s)
		}
	}
}

func TestSnapshotDeterministic(t *testing.T) {
	if Snapshot() != Snapshot() {
		t.Error("snapshot is not deterministic")
	}
}

func TestRenderReadOnly(t *testing.T) {
	r := Render("")
	if !strings.Contains(r, "migration specimen (v1)") {
		t.Errorf("unexpected render output: %s", r)
	}
}
