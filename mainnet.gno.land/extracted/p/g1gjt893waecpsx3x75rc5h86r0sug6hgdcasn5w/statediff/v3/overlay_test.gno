package statediff

import (
	"testing"

	"gno.land/p/nt/avl/v0"
)

func TestOverlayGetFallsBackToBase(t *testing.T) {
	base := avl.NewTree()
	base.Set("a", "1")
	o := NewOverlay(base)
	v, ok := o.Get("a")
	if !ok || v != "1" {
		t.Errorf("expected (1,true), got (%q,%v)", v, ok)
	}
	if o.Size() != 1 {
		t.Errorf("expected size 1, got %d", o.Size())
	}
}

func TestOverlaySetDoesNotMutateBase(t *testing.T) {
	base := avl.NewTree()
	base.Set("a", "1")
	o := NewOverlay(base)
	o.Set("a", "2")
	o.Set("b", "3")

	if v, _ := base.Get("a").(string); v != "1" {
		t.Errorf("base mutated: a=%q", v)
	}
	if base.Has("b") {
		t.Error("base should not have b")
	}
	if v, ok := o.Get("a"); !ok || v != "2" {
		t.Errorf("overlay a=%q", v)
	}
	if v, ok := o.Get("b"); !ok || v != "3" {
		t.Errorf("overlay b=%q", v)
	}
	if o.Size() != 2 {
		t.Errorf("expected size 2, got %d", o.Size())
	}
}

func TestOverlayRemove(t *testing.T) {
	base := avl.NewTree()
	base.Set("a", "1")
	base.Set("b", "2")
	o := NewOverlay(base)
	o.Remove("a")
	o.Remove("missing")

	if o.Has("a") {
		t.Error("a should be deleted")
	}
	if o.Size() != 1 {
		t.Errorf("expected size 1, got %d", o.Size())
	}
}

func TestOverlayRemoveThenSetRestores(t *testing.T) {
	base := avl.NewTree()
	base.Set("a", "1")
	o := NewOverlay(base)
	o.Remove("a")
	if o.Has("a") {
		t.Error("a should be deleted first")
	}
	o.Set("a", "9")
	if !o.Has("a") {
		t.Error("a should exist after re-set")
	}
	if v, ok := o.Get("a"); !ok || v != "9" {
		t.Errorf("a=%q", v)
	}
	if o.Size() != 1 {
		t.Errorf("expected size 1, got %d", o.Size())
	}
}

func TestCommitFlushesToBase(t *testing.T) {
	base := avl.NewTree()
	base.Set("a", "1")
	o := NewOverlay(base)
	o.Set("a", "2")
	o.Set("b", "3")
	o.Remove("a")

	// before commit, base is untouched
	if v, _ := base.Get("a").(string); v != "1" {
		t.Errorf("base a=%q before commit", v)
	}

	o.Commit()

	if base.Has("a") {
		t.Error("a should be removed from base after commit")
	}
	if v, _ := base.Get("b").(string); v != "3" {
		t.Errorf("base b=%q", v)
	}
	if o.Size() != 1 {
		t.Errorf("expected size 1 after commit, got %d", o.Size())
	}
	// overlay is now empty; reads fall through to base
	if v, ok := o.Get("b"); !ok || v != "3" {
		t.Errorf("post-commit b=%q", v)
	}
}

func TestCommitEmptyOverlayIsNoop(t *testing.T) {
	base := avl.NewTree()
	base.Set("a", "1")
	o := NewOverlay(base)
	o.Commit()
	if v, _ := base.Get("a").(string); v != "1" {
		t.Errorf("base a=%q", v)
	}
	if o.Size() != 1 {
		t.Errorf("expected size 1, got %d", o.Size())
	}
}

func TestNewOverlayNilBase(t *testing.T) {
	o := NewOverlay(nil)
	if o.Size() != 0 {
		t.Errorf("expected size 0, got %d", o.Size())
	}
	o.Set("x", "1")
	if v, ok := o.Get("x"); !ok || v != "1" {
		t.Errorf("x=%q", v)
	}
}

func TestNonStringBaseValuePanics(t *testing.T) {
	base := avl.NewTree()
	base.Set("a", 42) // non-string value
	o := NewOverlay(base)
	// Get must panic loudly instead of reporting the key as absent.
	defer func() {
		r := recover()
		if r == nil {
			t.Error("expected panic on non-string base value")
		}
	}()
	o.Get("a")
}

func TestNonStringOverlayValuePanics(t *testing.T) {
	base := avl.NewTree()
	o := NewOverlay(base)
	o.overlay.Set("a", 42) // bypass Set (which is typed) to plant a non-string
	defer func() {
		r := recover()
		if r == nil {
			t.Error("expected panic on non-string overlay value")
		}
	}()
	o.Get("a")
}

