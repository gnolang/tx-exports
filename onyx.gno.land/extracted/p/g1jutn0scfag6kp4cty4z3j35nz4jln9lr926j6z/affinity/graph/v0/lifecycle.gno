package graph

import "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v0"

// The lifecycle is the lineage map's, passed through so the owning realm
// never needs the *Map itself. See the lineage package for the rules.

func (g *Graph) State() lineage.State { return g.kv.State() }
func (g *Graph) Heir() string         { return g.kv.Heir() }
func (g *Graph) HeirActed() bool      { return g.kv.HeirActed() }
func (g *Graph) Mode() lineage.Mode   { return g.kv.Mode() }
func (g *Graph) Depth() int           { return g.kv.Depth() }
func (g *Graph) LocalSize() int       { return g.kv.LocalSize() }
func (g *Graph) Snapshots() int       { return g.kv.Snapshots() }

func (g *Graph) Pause(heir string) error { return g.kv.Pause(heir) }
func (g *Graph) Resume() error           { return g.kv.Resume() }
func (g *Graph) Freeze() error           { return g.kv.Freeze() }

// Free deletes one row on behalf of the heir. caller is the realm path the
// owning realm read off its crossing frame.
func (g *Graph) Free(caller, key string) error { return g.kv.Free(caller, key) }

// Migrate hands the heir up to n rows and deletes them here.
func (g *Graph) Migrate(caller string, n int) ([]lineage.Entry, error) {
	return g.kv.Migrate(caller, n)
}

// Absorb stores rows migrated from a paused parent, keeping this graph's own.
func (g *Graph) Absorb(entries []lineage.Entry) (int, error) { return g.kv.Absorb(entries) }

// Snapshot pins the graph and returns the pin's id.
func (g *Graph) Snapshot() (int, error) { return g.kv.Snapshot() }

// DropSnapshot releases a pin.
func (g *Graph) DropSnapshot(id int) error { return g.kv.DropSnapshot(id) }

// SnapshotView reads a pin as a graph.
func (g *Graph) SnapshotView(id int) (View, error) {
	r, err := g.kv.SnapshotReader(id)
	if err != nil {
		return View{}, err
	}
	return View{kv: r}, nil
}

// Pin is a caller-held snapshot, as a graph.
func (g *Graph) Pin() View { return View{kv: g.kv.Pin()} }

// IterateRows walks this layer's own rows, tombstones included: what a
// Migrate would hand over, in that order.
func (g *Graph) IterateRows(start, end string, cb func(e lineage.Entry) bool) bool {
	return g.kv.IterateLocal(start, end, cb)
}
