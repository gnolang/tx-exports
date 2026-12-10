// Package lineage is an ordered string map with a parent, a lifecycle and a
// way to be succeeded.
//
// It answers one question that every long-lived realm meets: the path is
// permanent, the code is permanent, the data keeps growing, so how does a
// second generation take over, or build on top, without a migration that
// moves everything in one transaction and without either side being able to
// wreck the other?
//
// # Layers
//
// A [Map] is a local tree, optionally over a parent [Reader]: a B+ tree, or a
// copy-on-write tree when built with [Options].Snapshots, the one that makes
// [Map.Snapshot] O(1) and costs about 4.4x the storage per row.
// Reads look locally first, then up the chain. A delete of a key the parent
// holds writes a tombstone, which masks it. Iteration merges every layer in
// key order, local winning, and is deterministic. A chain is at most
// [MaxDepth] layers deep, checked at attach time.
//
// The parent is any Reader: another realm's map handed out through [Map.View]
// (FOLLOW: later parent writes stay visible unless overridden here), or a
// pinned one from [Map.SnapshotReader] (SNAPSHOT: frozen at that moment).
//
// # Lifecycle
//
//		        Pause(heir)               Freeze()
//		Live ---------------> Paused     Live -----------> Frozen (forever)
//		  ^                     |
//		  +------ Resume() -----+  only until the heir has acted
//
//	  - Live: the owning realm writes.
//	  - Paused(heir): writes refused. Exactly one heir, a realm path, may call
//	    [Map.Free] (delete a key, which returns its storage deposit) and
//	    [Map.Migrate] (hand over up to [MaxMigrate] entries and delete them
//	    here, in one call). The heir can never set a value in this map.
//	  - Frozen: irreversible. Nobody writes, not the owner, not an heir. Any
//	    number of children may build on it, and none has any power over it.
//
// # Ownership
//
// The package holds no realm state and cannot see who calls it. The owning
// realm keeps its *Map unexported and hands other realms a Reader only; it
// passes the caller it verified to Free and Migrate. Handing a *Map itself to
// another realm would hand it the write methods, which is why no API here
// returns one.
//
// [Join] is the other way to build on a map: a successor keeps its own
// extension map keyed like the base, and reads both halves at once, while
// the base keeps receiving the writes (see DESIGN.md in the affinity
// package for the realm that does it).
package lineage

import (
	"errors"
	"strconv"
)

const (
	// MaxDepth bounds a chain, the map itself included. A read misses through
	// every layer, so this is the worst-case read multiplier.
	MaxDepth = 8
	// MaxMigrate bounds one Migrate call, so flattening a big map is many
	// bounded transactions rather than one that cannot fit in a block.
	MaxMigrate = 64
	// MaxSnapshots bounds the pins a map keeps for others. Every pin keeps
	// the nodes it shares alive after the map moves on, and somebody pays
	// for those bytes.
	MaxSnapshots = 32
)

// State is where a map is in its lifecycle.
type State int

const (
	Live State = iota
	Paused
	Frozen
)

func (s State) String() string {
	switch s {
	case Live:
		return "live"
	case Paused:
		return "paused"
	case Frozen:
		return "frozen"
	}
	return "unknown"
}

// Mode is how a map is attached to its parent. It only labels the map: the
// behaviour comes from which Reader was passed as the parent.
type Mode int

const (
	// Root has no parent.
	Root Mode = iota
	// Follow reads through a live parent.
	Follow
	// Pinned reads through a snapshot of a parent.
	Pinned
)

func (m Mode) String() string {
	switch m {
	case Root:
		return "root"
	case Follow:
		return "follow"
	case Pinned:
		return "pinned"
	}
	return "unknown"
}

// Reader is the stable read surface of a map, and the only thing one realm
// should hand another. Ranges are [start, end) in both directions; an empty
// bound is open; a callback returns true to stop.
type Reader interface {
	Get(key string) (string, bool)
	Has(key string) bool
	Iterate(start, end string, cb func(key, value string) bool) bool
	ReverseIterate(start, end string, cb func(key, value string) bool) bool
}

// depther is implemented by every Reader this package hands out, so a chain
// can be bounded at attach time. A foreign Reader counts as one layer.
type depther interface {
	Depth() int
}

// Entry is one stored entry of a single layer, as Migrate hands it over.
type Entry struct {
	Key   string
	Value string
	// Deleted marks a tombstone: the key was deleted in that layer, masking
	// whatever its parent held.
	Deleted bool
}

// Map is one layer of a lineage. The zero value is not usable: use [New],
// [NewChild] or [NewWith].
type Map struct {
	local     store
	parent    Reader
	mode      Mode
	depth     int
	state     State
	heir      string
	heirActed bool
	snaps     map[int]cowStore // nil unless Options.Snapshots
	lastSnap  int              // ids are never reused, so a dropped id stays dead
}

// Options choose what a map is built on, once, at construction.
type Options struct {
	// Snapshots puts the map on a copy-on-write tree, which is what makes
	// Snapshot and Pin O(1). It costs about 4.4x the storage per row
	// (measured on gno master 4c8ca19: 2,165 B against 492 B for an 84-byte
	// key and an 11-byte value), and every overwrite copies a path, so ask
	// for it only where a snapshot is actually taken. Off, the map is a B+
	// tree and Snapshot and Pin are refused.
	Snapshots bool
}

// New is a root map on a B+ tree, without snapshots.
func New() *Map {
	m, _ := NewWith(nil, Root, Options{})
	return m
}

// NewChild is a map over parent, on a B+ tree, without snapshots. mode labels
// the attachment: Follow for a live Reader, Pinned for a snapshot.
func NewChild(parent Reader, mode Mode) (*Map, error) {
	return NewWith(parent, mode, Options{})
}

// NewWith is New (parent nil, mode Root) or NewChild, with options.
func NewWith(parent Reader, mode Mode, o Options) (*Map, error) {
	m := &Map{mode: mode, depth: 1}
	if o.Snapshots {
		m.local, m.snaps = newCow(), map[int]cowStore{}
	} else {
		m.local = newFlat()
	}
	if parent == nil {
		if mode != Root {
			return nil, errors.New("lineage: a " + mode.String() + " child needs a parent")
		}
		return m, nil
	}
	if mode == Root {
		return nil, errors.New("lineage: a child cannot be a root; pass Follow or Pinned")
	}
	d := 1
	if dd, ok := parent.(depther); ok {
		d = dd.Depth()
	}
	if d+1 > MaxDepth {
		return nil, errors.New("lineage: chain would be " + strconv.Itoa(d+1) +
			" layers deep, the limit is " + strconv.Itoa(MaxDepth))
	}
	m.parent, m.depth = parent, d+1
	return m, nil
}

func (m *Map) layer() layer { return layer{tree: m.local, parent: m.parent, depth: m.depth} }

// CanSnapshot reports whether the map was built with Options.Snapshots.
func (m *Map) CanSnapshot() bool { return m.snaps != nil }

func (m *Map) cow() (cowStore, error) {
	cs, ok := m.local.(cowStore)
	if !ok {
		return cowStore{}, errors.New("lineage: this map was built without Options.Snapshots")
	}
	return cs, nil
}

// State is where the map is in its lifecycle.
func (m *Map) State() State { return m.state }

// Heir is the realm path named by Pause, or "".
func (m *Map) Heir() string { return m.heir }

// HeirActed reports whether the heir has freed or migrated anything yet.
func (m *Map) HeirActed() bool { return m.heirActed }

// Mode is how the map is attached.
func (m *Map) Mode() Mode { return m.mode }

// Parent is the Reader this map reads through, nil for a root. It is the
// value passed at construction or to Reparent, read-only like every Reader.
func (m *Map) Parent() Reader { return m.parent }

// Reparent swaps the Reader a Follow map reads through, for a successor of
// the old one (typically the heir of a paused parent, which reads the same
// rows before and after migrating them). This package cannot tell whether
// the new parent holds the same data: the caller checks that, and the graph
// package does. The depth bound is checked again. A map already attached to
// this one through View follows the move at once (View reads this map live,
// parent included) and keeps the depth it recorded at attach time. Refused
// unless Live, and for a root or a pinned map, whose parent is fixed by
// definition.
func (m *Map) Reparent(parent Reader) error {
	if err := m.writable(); err != nil {
		return err
	}
	if m.mode != Follow {
		return errors.New("lineage: only a follow map can change parent (this one is " + m.mode.String() + ")")
	}
	if parent == nil {
		return errors.New("lineage: a follow map needs a parent")
	}
	d := 1
	if dd, ok := parent.(depther); ok {
		d = dd.Depth()
	}
	if d+1 > MaxDepth {
		return errors.New("lineage: chain would be " + strconv.Itoa(d+1) +
			" layers deep, the limit is " + strconv.Itoa(MaxDepth))
	}
	m.parent, m.depth = parent, d+1
	return nil
}

// Detach makes a Follow map a root once its parent holds nothing at all: the
// heir that migrated every row stops reading through an empty ancestor, so
// a read miss stops walking it and a chain of successive heirs never hits
// MaxDepth. Its tombstones become dead weight (they masked rows that are
// gone) and still read as absent. Refused unless Live and Follow, and while
// the parent has any key: one seek decides.
func (m *Map) Detach() error {
	if err := m.writable(); err != nil {
		return err
	}
	if m.mode != Follow {
		return errors.New("lineage: only a follow map can detach (this one is " + m.mode.String() + ")")
	}
	if m.parent.Iterate("", "", func(string, string) bool { return true }) {
		return errors.New("lineage: the parent still holds entries; migrate them first")
	}
	m.parent, m.depth, m.mode = nil, 1, Root
	return nil
}

// Depth is how many layers a read can traverse, this one included.
func (m *Map) Depth() int { return m.depth }

// LocalSize is how many entries this layer stores, tombstones included. The
// merged size is deliberately not offered: it costs a full walk.
func (m *Map) LocalSize() int { return m.local.Size() }

// Snapshots is how many pins the map currently keeps.
func (m *Map) Snapshots() int { return len(m.snaps) }

// Get is the merged value for key.
func (m *Map) Get(key string) (string, bool) { return m.layer().Get(key) }

// Has reports whether Get would find key.
func (m *Map) Has(key string) bool { return m.layer().Has(key) }

// Iterate walks the merged map in [start, end), ascending.
func (m *Map) Iterate(start, end string, cb func(key, value string) bool) bool {
	return m.layer().Iterate(start, end, cb)
}

// ReverseIterate walks the merged map in [start, end), descending.
func (m *Map) ReverseIterate(start, end string, cb func(key, value string) bool) bool {
	return m.layer().ReverseIterate(start, end, cb)
}

// IterateLocal walks this layer's own entries only, tombstones included.
func (m *Map) IterateLocal(start, end string, cb func(e Entry) bool) bool {
	return m.local.Iterate(start, end, func(k, raw string) bool {
		return cb(toEntry(k, raw))
	})
}

// View is a live, read-only handle on the merged map: what a child realm
// passes to NewChild to Follow this one. Live all the way: it reads this
// map's current layer on every call, so a later Reparent or Detach of this
// map is followed by everything attached to it. Two Views of one map are
// equal (==), which is how the graph package recognises an heir's parent.
func (m *Map) View() Reader { return view{m: m} }

// view is the live handle View returns. Its one field is unexported, so a
// holder can read through it and never reach the *Map's write methods.
type view struct{ m *Map }

func (v view) Get(key string) (string, bool) { return v.m.layer().Get(key) }
func (v view) Has(key string) bool           { return v.m.layer().Has(key) }
func (v view) Iterate(start, end string, cb func(key, value string) bool) bool {
	return v.m.layer().Iterate(start, end, cb)
}
func (v view) ReverseIterate(start, end string, cb func(key, value string) bool) bool {
	return v.m.layer().ReverseIterate(start, end, cb)
}
func (v view) Depth() int { return v.m.depth }

// Set writes key in this layer. Refused unless Live, and for an empty key.
func (m *Map) Set(key, value string) error {
	if err := m.writable(); err != nil {
		return err
	}
	if key == "" {
		return errors.New("lineage: empty key")
	}
	m.local.Set(key, valuePrefix+value)
	return nil
}

// Delete removes key from the merged view. When the parent still holds it, a
// tombstone is written here instead of removing anything. It reports whether
// the merged view changed.
//
// Under FOLLOW the tombstone stays until this layer writes the key again: if
// the parent later removes the key and adds it back, the re-added value stays
// hidden here. This layer said "not this key", and a later parent write does
// not overrule it, the same way a local value keeps winning over a newer
// parent value. Write the key here, or Delete it once the parent no longer
// holds it (which drops the tombstone), to read through again.
func (m *Map) Delete(key string) (bool, error) {
	if err := m.writable(); err != nil {
		return false, err
	}
	raw, local := m.local.Get(key)
	if m.parent != nil && m.parent.Has(key) {
		if local && raw == tombstone {
			return false, nil
		}
		m.local.Set(key, tombstone)
		return true, nil
	}
	if !local {
		return false, nil
	}
	m.local.Remove(key)
	// A tombstone whose parent key is gone hid nothing: dropping it changes
	// nothing anybody can read, and returns its deposit.
	return raw != tombstone, nil
}

func (m *Map) writable() error {
	switch m.state {
	case Paused:
		return errors.New("lineage: paused, writes are refused (heir: " + m.heir + ")")
	case Frozen:
		return errors.New("lineage: frozen, nobody writes")
	}
	return nil
}

// Pause stops all writes and names the single realm allowed to free and
// migrate this map's entries. Only a Live map can be paused.
func (m *Map) Pause(heir string) error {
	if m.state != Live {
		return errors.New("lineage: only a live map can be paused (this one is " + m.state.String() + ")")
	}
	if heir == "" {
		return errors.New("lineage: pausing needs an heir")
	}
	m.state, m.heir = Paused, heir
	return nil
}

// Resume returns a Paused map to Live. It is refused once the heir has freed
// or migrated anything: from then on the map is partly emptied and the heir
// holds the rest, so going back would silently lose data.
func (m *Map) Resume() error {
	if m.state != Paused {
		return errors.New("lineage: only a paused map can resume (this one is " + m.state.String() + ")")
	}
	if m.heirActed {
		return errors.New("lineage: the heir has already taken entries; resuming would lose them")
	}
	m.state, m.heir = Live, ""
	return nil
}

// Freeze makes the map immutable forever. Only a Live map can be frozen, so a
// map handed to an heir has to be resumed first, which in turn is only
// possible while the heir has done nothing.
func (m *Map) Freeze() error {
	if m.state != Live {
		return errors.New("lineage: only a live map can be frozen (this one is " + m.state.String() + ")")
	}
	m.state = Frozen
	return nil
}

func (m *Map) assertHeir(caller string) error {
	if m.state != Paused {
		return errors.New("lineage: only a paused map has an heir (this one is " + m.state.String() + ")")
	}
	if caller == "" || caller != m.heir {
		return errors.New("lineage: " + caller + " is not the heir")
	}
	return nil
}

// Free deletes key from this layer on behalf of the heir, returning its
// storage deposit to whoever signs the transaction. It removes whatever the
// layer stores for key, value or tombstone; freeing a tombstone re-exposes
// the parent's value, so an heir that follows this map should Migrate those.
func (m *Map) Free(caller, key string) error {
	if err := m.assertHeir(caller); err != nil {
		return err
	}
	if !m.local.Remove(key) {
		return errors.New("lineage: nothing stored at " + strconv.Quote(key))
	}
	m.heirActed = true
	return nil
}

// Migrate hands the heir up to n of this layer's entries, lowest keys first,
// and deletes them here in the same call. The heir stores them (Absorb) in
// the same transaction, so nothing is ever in neither place. Calling it
// until it returns nothing flattens the map into the heir.
func (m *Map) Migrate(caller string, n int) ([]Entry, error) {
	if err := m.assertHeir(caller); err != nil {
		return nil, err
	}
	if n < 1 || n > MaxMigrate {
		return nil, errors.New("lineage: migrate between 1 and " + strconv.Itoa(MaxMigrate) +
			" entries per call, not " + strconv.Itoa(n))
	}
	out := make([]Entry, 0, n)
	m.IterateLocal("", "", func(e Entry) bool {
		out = append(out, e)
		return len(out) >= n
	})
	for _, e := range out {
		m.local.Remove(e.Key)
	}
	if len(out) > 0 {
		m.heirActed = true
	}
	return out, nil
}

// Absorb stores migrated entries in this layer, skipping every key this layer
// already holds: what the heir wrote itself is newer than what it inherits.
// A tombstone is kept only while the parent still has something to mask. It
// returns how many entries were written.
func (m *Map) Absorb(entries []Entry) (int, error) {
	if err := m.writable(); err != nil {
		return 0, err
	}
	n := 0
	for _, e := range entries {
		if e.Key == "" || m.local.Has(e.Key) {
			continue
		}
		if e.Deleted {
			if m.parent != nil && m.parent.Has(e.Key) {
				m.local.Set(e.Key, tombstone)
				n++
			}
			continue
		}
		m.local.Set(e.Key, valuePrefix+e.Value)
		n++
	}
	return n, nil
}

// Snapshot pins this layer as it is now and returns the pin's id, from 1;
// ids are never reused. It is O(1): the pin shares every node until the map
// writes again. A pin covers this layer only; the parent it reads through
// stays whatever it was given as, so pin a root for a fully frozen view.
// Refused on a map built without Options.Snapshots, and on a frozen one,
// which needs no pin: it is its own snapshot.
func (m *Map) Snapshot() (int, error) {
	cs, err := m.cow()
	if err != nil {
		return 0, err
	}
	if m.state == Frozen {
		return 0, errors.New("lineage: frozen, read the map itself: it will never change")
	}
	if len(m.snaps) >= MaxSnapshots {
		return 0, errors.New("lineage: " + strconv.Itoa(MaxSnapshots) + " snapshots already kept; drop one first")
	}
	m.lastSnap++
	m.snaps[m.lastSnap] = cs.clone()
	return m.lastSnap, nil
}

// DropSnapshot releases a pin, letting the nodes only it kept alive go.
func (m *Map) DropSnapshot(id int) error {
	if _, ok := m.snaps[id]; !ok {
		return errors.New("lineage: no snapshot " + strconv.Itoa(id))
	}
	delete(m.snaps, id)
	return nil
}

// SnapshotReader is a read-only handle on a pin this map keeps.
func (m *Map) SnapshotReader(id int) (Reader, error) {
	s, ok := m.snaps[id]
	if !ok {
		return nil, errors.New("lineage: no snapshot " + strconv.Itoa(id))
	}
	return layer{tree: s, parent: m.parent, depth: m.depth}, nil
}

// Pin is a snapshot the CALLER keeps instead of the map: a Reader over an
// O(1) clone of this layer. Another realm may persist one, but the nodes it
// keeps alive stay billed to this map's realm (DESIGN.md has the
// measurement), so a realm should pin only maps it owns. SnapshotReader is
// the form whose cost the owner controls.
func (m *Map) Pin() (Reader, error) {
	cs, err := m.cow()
	if err != nil {
		return nil, err
	}
	return layer{tree: cs.clone(), parent: m.parent, depth: m.depth}, nil
}

func toEntry(k, raw string) Entry {
	if raw == tombstone {
		return Entry{Key: k, Deleted: true}
	}
	return Entry{Key: k, Value: raw[len(valuePrefix):]}
}
