package statediff

import (
	"testing"

	"gno.land/p/nt/avl/v0"
)

func TestComputeDiffAddedModifiedDeleted(t *testing.T) {
	base := avl.NewTree()
	base.Set("a", "1")
	base.Set("b", "2")
	o := NewOverlay(base)

	o.Set("a", "10") // modified
	o.Set("c", "3")  // added
	o.Remove("b")     // deleted

	entries := o.ComputeDiff()
	if len(entries) != 3 {
		t.Fatalf("expected 3 entries, got %d", len(entries))
	}

	// deterministic order: a, b, c
	if entries[0].Key != "a" || entries[0].Kind != DiffModified {
		t.Errorf("entry0 = %+v", entries[0])
	}
	if entries[0].OldValue != "1" || entries[0].NewValue != "10" {
		t.Errorf("entry0 values = %q -> %q", entries[0].OldValue, entries[0].NewValue)
	}
	if entries[1].Key != "b" || entries[1].Kind != DiffDeleted {
		t.Errorf("entry1 = %+v", entries[1])
	}
	if entries[1].OldValue != "2" {
		t.Errorf("entry1 old = %q", entries[1].OldValue)
	}
	if entries[2].Key != "c" || entries[2].Kind != DiffAdded {
		t.Errorf("entry2 = %+v", entries[2])
	}
	if entries[2].NewValue != "3" {
		t.Errorf("entry2 new = %q", entries[2].NewValue)
	}
}

func TestComputeDiffNoChanges(t *testing.T) {
	base := avl.NewTree()
	base.Set("a", "1")
	o := NewOverlay(base)
	entries := o.ComputeDiff()
	if len(entries) != 0 {
		t.Errorf("expected 0 entries, got %d", len(entries))
	}
}

func TestComputeDiffSetSameValueIsNoop(t *testing.T) {
	base := avl.NewTree()
	base.Set("a", "1")
	o := NewOverlay(base)
	o.Set("a", "1")
	entries := o.ComputeDiff()
	if len(entries) != 0 {
		t.Errorf("expected 0 entries, got %d", len(entries))
	}
}

func TestComputeDiffRemoveMissingKeyIsNoop(t *testing.T) {
	base := avl.NewTree()
	base.Set("a", "1")
	o := NewOverlay(base)
	o.Remove("zzz")
	entries := o.ComputeDiff()
	if len(entries) != 0 {
		t.Errorf("expected 0 entries, got %d", len(entries))
	}
}

func TestComputeDiffDeterministic(t *testing.T) {
	base := avl.NewTree()
	base.Set("k1", "1")
	base.Set("k2", "2")
	base.Set("k3", "3")
	o := NewOverlay(base)
	o.Set("k2", "20")
	o.Set("k4", "4")
	o.Remove("k1")

	e1 := o.ComputeDiff()
	e2 := o.ComputeDiff()
	if len(e1) != len(e2) {
		t.Fatalf("length mismatch: %d vs %d", len(e1), len(e2))
	}
	for i := range e1 {
		if e1[i].Key != e2[i].Key || e1[i].Kind != e2[i].Kind {
			t.Errorf("entry %d differs: %+v vs %+v", i, e1[i], e2[i])
		}
	}
}

func TestSummarize(t *testing.T) {
	base := avl.NewTree()
	base.Set("admin/owner", "alice")
	base.Set("plain", "1")
	o := NewOverlay(base)
	o.Set("admin/owner", "bob") // critical
	o.Set("added", "x")         // added
	o.Remove("plain")           // deleted

	s := Summarize(o.ComputeDiff())
	if s.Added != 1 || s.Modified != 1 || s.Deleted != 1 {
		t.Errorf("summary = %+v", s)
	}
	if s.Critical != 1 {
		t.Errorf("expected 1 critical, got %d", s.Critical)
	}
}

func TestDiffKindString(t *testing.T) {
	if DiffAdded.String() != "ADDED" || DiffModified.String() != "MODIFIED" || DiffDeleted.String() != "DELETED" {
		t.Error("kind strings wrong")
	}
}

