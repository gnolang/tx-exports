package statediff

import (
	"gno.land/p/nt/avl/v0"
)

// OverlayTree is a Copy-on-Write view over a base *avl.Tree.
// All writes go to the overlay or the deleted tracker; the base tree
// is never mutated until Commit() is called.
//
// Values are typed as string so that ComputeDiff can serialize them
// deterministically without reflection (Gno has no runtime reflect).
type OverlayTree struct {
	base    *avl.Tree
	overlay *avl.Tree
	deleted *avl.Tree // key -> "1" for deleted keys (deterministic iteration)
	size    int        // maintained effective size
}

// NewOverlay wraps a base tree. The base is read-only while the
// overlay is alive. Pass nil to start from an empty base.
func NewOverlay(base *avl.Tree) *OverlayTree {
	if base == nil {
		base = avl.NewTree()
	}
	return &OverlayTree{
		base:    base,
		overlay: avl.NewTree(),
		deleted: avl.NewTree(),
		size:    base.Size(),
	}
}

// Get returns the effective value for key. It checks the deleted
// tracker first, then the overlay, then the base tree.
//
// Values must be strings: the overlay is typed for string values so that
// ComputeDiff can serialize them deterministically. A non-string value in
// either tree is a programming error — panic loudly rather than silently
// treating the key as absent (which would corrupt size accounting and
// emit ADDED instead of MODIFIED diffs).
func (o *OverlayTree) Get(key string) (string, bool) {
	if o.deleted.Has(key) {
		return "", false
	}
	if v, ok := o.overlay.Get(key).(string); ok {
		return v, true
	}
	if o.overlay.Has(key) {
		panic("statediff: overlay values must be strings")
	}
	if v, ok := o.base.Get(key).(string); ok {
		return v, true
	}
	if o.base.Has(key) {
		panic("statediff: base values must be strings")
	}
	return "", false
}

// Has reports whether key exists in the effective view.
func (o *OverlayTree) Has(key string) bool {
	_, ok := o.Get(key)
	return ok
}

// Set writes key to the overlay. The base tree is untouched.
func (o *OverlayTree) Set(key string, value string) {
	if _, ok := o.Get(key); !ok {
		o.size++
	}
	o.deleted.Remove(key)
	o.overlay.Set(key, value)
}

// Remove marks key as deleted. It is recorded in the deleted tracker
// so ComputeDiff can emit a DELETED entry even if the key only exists
// in the base tree.
func (o *OverlayTree) Remove(key string) {
	if _, ok := o.Get(key); ok {
		o.size--
	}
	o.overlay.Remove(key)
	o.deleted.Set(key, "1")
}

// Size returns the effective number of keys.
func (o *OverlayTree) Size() int {
	return o.size
}

// Base returns the underlying base tree (read-only use).
func (o *OverlayTree) Base() *avl.Tree {
	return o.base
}

// Overlay returns the write overlay (read-only use).
func (o *OverlayTree) Overlay() *avl.Tree {
	return o.overlay
}

// Deleted returns the deleted-key tracker (read-only use).
func (o *OverlayTree) Deleted() *avl.Tree {
	return o.deleted
}

// Commit atomically flushes the overlay and deleted tracker into the
// base tree. It is a no-op if there is nothing to flush. After Commit,
// the overlay is empty and can be reused or discarded.
func (o *OverlayTree) Commit() {
	o.deleted.Iterate("", "", func(key string, _ any) bool {
		o.base.Remove(key)
		return false
	})
	o.overlay.Iterate("", "", func(key string, value any) bool {
		o.base.Set(key, value)
		return false
	})
	o.deleted = avl.NewTree()
	o.overlay = avl.NewTree()
	o.size = o.base.Size()
}

