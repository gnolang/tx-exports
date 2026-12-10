package graph

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v2"
)

// The lifecycle is the lineage map's, passed through so the owning realm
// never needs the *Map itself. See the lineage package for the rules.

func (g *Graph) State() lineage.State { return g.kv.State() }
func (g *Graph) Heir() string         { return g.kv.Heir() }
func (g *Graph) HeirActed() bool      { return g.kv.HeirActed() }
func (g *Graph) Mode() lineage.Mode   { return g.kv.Mode() }
func (g *Graph) Depth() int           { return g.kv.Depth() }
func (g *Graph) LocalSize() int       { return g.kv.LocalSize() }
func (g *Graph) Snapshots() int       { return g.kv.Snapshots() }
func (g *Graph) CanSnapshot() bool    { return g.kv.CanSnapshot() }

func (g *Graph) Pause(heir string) error { return g.kv.Pause(heir) }

// Detach makes an heir a root once its parent holds nothing at all
// (lineage.Map.Detach): after a full migration a read miss stops walking the
// empty ancestor, and successive heirs never reach lineage.MaxDepth. Refused
// on a child that owns its scopes, which reads the rest of its parent for
// good. Followers that reparented onto this graph keep reading it.
func (g *Graph) Detach() error {
	if g.owns {
		return errors.New("graph: a child that owns its scopes reads its parent for good; only an heir detaches")
	}
	return g.kv.Detach()
}
func (g *Graph) Resume() error           { return g.kv.Resume() }
func (g *Graph) Freeze() error           { return g.kv.Freeze() }

// Free deletes one row on behalf of the heir. caller is the realm path the
// owning realm read off its crossing frame. It is a raw row power: freeing
// an o/ row leaves its i/ twin and the other side's copy of the weight, so an
// heir frees only rows it has already superseded with its own.
func (g *Graph) Free(caller, key string) error { return g.kv.Free(caller, key) }

// Migrate hands the heir up to n rows and deletes them here.
func (g *Graph) Migrate(caller string, n int) ([]lineage.Entry, error) {
	return g.kv.Migrate(caller, n)
}

// Absorb stores rows migrated from a paused parent, keeping this graph's own.
//
// Refused on a child that owns its scopes (built without Options.Heir):
// the parent's rows under its prefix would land beside the child's own
// derived rows, which were computed without them.
func (g *Graph) Absorb(entries []lineage.Entry) (int, error) {
	if g.owns {
		return 0, errors.New("graph: this child owns its scopes and hides its parent's rows there; an heir that absorbs is built with Options.Heir")
	}
	// A row outside the prefix is an error, not a skip: the parent already
	// deleted it, so dropping it here would lose it, and keeping it would
	// strand its deposit in a graph that can never write or remove it. The
	// panic the realm turns this into reverts the Migrate that handed it
	// over. NewChild makes it unreachable (an heir takes its parent's prefix
	// exactly, and a graph only ever stores rows under its own); this is the
	// second lock.
	for _, e := range entries {
		if s, ok := scopeOf(e.Key); !ok || !strings.HasPrefix(s, g.prefix) {
			return 0, errors.New("graph: " + strconv.Quote(e.Key) + " is outside this graph's prefix " +
				strconv.Quote(g.prefix) + "; refusing the whole batch so the migration reverts")
		}
	}
	return g.kv.Absorb(entries)
}

// Snapshot pins the graph and returns the pin's id. Needs Options.Snapshots.
func (g *Graph) Snapshot() (int, error) { return g.kv.Snapshot() }

// DropSnapshot releases a pin.
func (g *Graph) DropSnapshot(id int) error { return g.kv.DropSnapshot(id) }

// SnapshotView reads a pin as a graph. A child built over it attaches as
// Pinned.
func (g *Graph) SnapshotView(id int) (View, error) {
	r, err := g.kv.SnapshotReader(id)
	if err != nil {
		return View{}, err
	}
	return View{kv: r, pinned: true, prefix: g.prefix, hl: g.hl}, nil
}

// Pin is a caller-held snapshot, as a graph. Needs Options.Snapshots.
func (g *Graph) Pin() (View, error) {
	r, err := g.kv.Pin()
	if err != nil {
		return View{}, err
	}
	return View{kv: r, pinned: true, prefix: g.prefix, hl: g.hl}, nil
}
