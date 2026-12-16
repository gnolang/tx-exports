package statediff

import (
	"gno.land/p/nt/avl/v0"
)

// DiffKind is the kind of change for one key.
type DiffKind uint8

const (
	DiffAdded DiffKind = iota
	DiffModified
	DiffDeleted
)

func (k DiffKind) String() string {
	switch k {
	case DiffAdded:
		return "ADDED"
	case DiffModified:
		return "MODIFIED"
	case DiffDeleted:
		return "DELETED"
	}
	return "UNKNOWN"
}

// DiffEntry is one deterministic state change.
type DiffEntry struct {
	Key      string
	Kind     DiffKind
	OldValue string // "" for ADDED
	NewValue string // "" for DELETED
}

// ComputeDiff returns a deterministic, key-sorted list of changes
// between the base tree and the effective overlay view.
//
// Ordering: keys are visited in ascending order (avl iteration).
// For a given key, at most one entry is produced; the kind is derived
// from whether the key exists in base and/or the effective view.
func (o *OverlayTree) ComputeDiff() []DiffEntry {
	// Collect all keys that could have changed: overlay keys, deleted
	// keys, and base keys (base keys are only needed to detect
	// deletions, which are already in the deleted tracker).
	keys := avl.NewTree()
	o.overlay.Iterate("", "", func(key string, value any) bool {
		keys.Set(key, value)
		return false
	})
	o.deleted.Iterate("", "", func(key string, value any) bool {
		keys.Set(key, value)
		return false
	})

	entries := []DiffEntry{}
	keys.Iterate("", "", func(key string, _ any) bool {
		baseVal, inBase := o.baseString(key)
		effVal, inEff := o.Get(key)

		switch {
		case inEff && !inBase:
			entries = append(entries, DiffEntry{Key: key, Kind: DiffAdded, NewValue: effVal})
		case !inEff && inBase:
			entries = append(entries, DiffEntry{Key: key, Kind: DiffDeleted, OldValue: baseVal})
		case inEff && inBase && effVal != baseVal:
			entries = append(entries, DiffEntry{Key: key, Kind: DiffModified, OldValue: baseVal, NewValue: effVal})
		}
		return false
	})
	return entries
}

// baseString reads a string value from the base tree, panicking if the
// key exists with a non-string value (the overlay is string-typed; a
// non-string base value would otherwise be silently treated as absent,
// corrupting size accounting and diff kinds).
func (o *OverlayTree) baseString(key string) (string, bool) {
	if !o.base.Has(key) {
		return "", false
	}
	v, ok := o.base.Get(key).(string)
	if !ok {
		panic("statediff: base values must be strings")
	}
	return v, true
}

// DiffSummary is a compact, render-friendly summary of a diff.
type DiffSummary struct {
	Added    int
	Modified int
	Deleted  int
	Critical int // keys whose names start with "critical/" or "admin/"
}

// Summarize counts entries and flags critical keys.
func Summarize(entries []DiffEntry) DiffSummary {
	s := DiffSummary{}
	for _, e := range entries {
		switch e.Kind {
		case DiffAdded:
			s.Added++
		case DiffModified:
			s.Modified++
		case DiffDeleted:
			s.Deleted++
		}
		if isCriticalKey(e.Key) {
			s.Critical++
		}
	}
	return s
}

func isCriticalKey(key string) bool {
	if len(key) >= 9 && key[:9] == "critical/" {
		return true
	}
	if len(key) >= 6 && key[:6] == "admin/" {
		return true
	}
	return false
}

