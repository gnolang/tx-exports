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
// A [Map] is a local copy-on-write tree, optionally over a parent [Reader].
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
//	        Pause(heir)               Freeze()
//	Live ---------------> Paused     Live -----------> Frozen (forever)
//	  ^                     |
//	  +------ Resume() -----+  only until the heir has acted
//
//   - Live: the owning realm writes.
//   - Paused(heir): writes refused. Exactly one heir, a realm path, may call
//     [Map.Free] (delete a key, which returns its storage deposit) and
//     [Map.Migrate] (hand over up to [MaxMigrate] entries and delete them
//     here, in one call). The heir can never set a value in this map.
//   - Frozen: irreversible. Nobody writes, not the owner, not an heir. Any
//     number of children may build on it, and none has any power over it.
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

	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/cow/v0"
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

// Map is one layer of a lineage. The zero value is not usable: use [New] or
// [NewChild].
type Map struct {
	local     *cow.Tree
	parent    Reader
	mode      Mode
	depth     int
	state     State
	heir      string
	heirActed bool
	snaps     []*cow.Tree // a dropped snapshot leaves a nil, so ids are stable
}

// New is a root map.
func New() *Map {
	return &Map{local: cow.NewTree(), mode: Root, depth: 1}
}

// NewChild is a map over parent. mode labels the attachment: Follow for a
// live Reader, Pinned for a snapshot.
func NewChild(parent Reader, mode Mode) (*Map, error) {
	if parent == nil {
		return nil, errors.New("lineage: a child needs a parent; use New for a root")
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
	return &Map{local: cow.NewTree(), parent: parent, mode: mode, depth: d + 1}, nil
}

func (m *Map) layer() layer { return layer{tree: m.local, parent: m.parent, depth: m.depth} }

// State is where the map is in its lifecycle.
func (m *Map) State() State { return m.state }

// Heir is the realm path named by Pause, or "".
func (m *Map) Heir() string { return m.heir }

// HeirActed reports whether the heir has freed or migrated anything yet.
func (m *Map) HeirActed() bool { return m.heirActed }

// Mode is how the map is attached.
func (m *Map) Mode() Mode { return m.mode }

// Depth is how many layers a read can traverse, this one included.
func (m *Map) Depth() int { return m.depth }

// LocalSize is how many entries this layer stores, tombstones included. The
// merged size is deliberately not offered: it costs a full walk.
func (m *Map) LocalSize() int { return m.local.Size() }

// Snapshots is how many pins the map currently keeps.
func (m *Map) Snapshots() int {
	n := 0
	for _, s := range m.snaps {
		if s != nil {
			n++
		}
	}
	return n
}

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
	return rawTree{m.local}.Iterate(start, end, func(k, raw string) bool {
		return cb(toEntry(k, raw))
	})
}

// View is a live, read-only handle on the merged map: what a child realm
// passes to NewChild to Follow this one.
func (m *Map) View() Reader { return m.layer() }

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
func (m *Map) Delete(key string) (bool, error) {
	if err := m.writable(); err != nil {
		return false, err
	}
	if m.parent != nil && m.parent.Has(key) {
		if v, ok := m.local.Get(key); ok && v.(string) == tombstone {
			return false, nil
		}
		m.local.Set(key, tombstone)
		return true, nil
	}
	_, removed := m.local.Remove(key)
	return removed, nil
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
	if _, removed := m.local.Remove(key); !removed {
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

// Snapshot pins this layer as it is now and returns the pin's id, from 1. It
// is O(1): the pin shares every node until the map writes again. A pin covers
// this layer only; the parent it reads through stays whatever it was given
// as, so pin a root for a fully frozen view.
func (m *Map) Snapshot() (int, error) {
	if m.Snapshots() >= MaxSnapshots {
		return 0, errors.New("lineage: " + strconv.Itoa(MaxSnapshots) + " snapshots already kept; drop one first")
	}
	m.snaps = append(m.snaps, m.local.Clone())
	return len(m.snaps), nil
}

// DropSnapshot releases a pin, letting the nodes only it kept alive go.
func (m *Map) DropSnapshot(id int) error {
	if id < 1 || id > len(m.snaps) || m.snaps[id-1] == nil {
		return errors.New("lineage: no snapshot " + strconv.Itoa(id))
	}
	m.snaps[id-1] = nil
	return nil
}

// SnapshotReader is a read-only handle on a pin this map keeps.
func (m *Map) SnapshotReader(id int) (Reader, error) {
	if id < 1 || id > len(m.snaps) || m.snaps[id-1] == nil {
		return nil, errors.New("lineage: no snapshot " + strconv.Itoa(id))
	}
	return layer{tree: m.snaps[id-1], parent: m.parent, depth: m.depth}, nil
}

// Pin is a snapshot the CALLER keeps instead of the map: a Reader over an
// O(1) clone of this layer. Whether another realm may persist one depends on
// the chain's cross-realm ownership rules; DESIGN.md records what was
// measured. SnapshotReader is the form that never depends on it.
func (m *Map) Pin() Reader {
	return layer{tree: m.local.Clone(), parent: m.parent, depth: m.depth}
}

func toEntry(k, raw string) Entry {
	if raw == tombstone {
		return Entry{Key: k, Deleted: true}
	}
	return Entry{Key: k, Value: raw[len(valuePrefix):]}
}
