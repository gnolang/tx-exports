// Package snapshot is a contest with rounds: entrants declare affinities in
// the contest's own graph, anyone closes a round once RoundBlocks have
// passed, and each closed round's standings are a snapshot that nothing
// declared afterwards can move.
//
// It is the one realm here built with graph.Options{Snapshots: true}, and
// that is the point: a snapshot needs the copy-on-write tree, which costs
// about 4.4x the storage per row of the B+ tree the canonical graph uses, so
// only the realm that takes snapshots pays for them. Snapshot is O(1): a pin
// shares every node with the live graph until the graph is written again.
// The contest keeps the last Keep rounds and drops older pins, so the nodes
// only they kept alive are released.
package snapshot

import (
	"chain/runtime"
	"strconv"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v2"
	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
)

const (
	// RoundBlocks is how long a round lasts at least.
	RoundBlocks = 100
	// Keep is how many closed rounds stay readable.
	Keep = 4
)

var (
	g         = mustGraph()
	rounds    []int // snapshot ids, oldest first
	closed    int   // rounds closed so far, the number of the last one
	lastClose int64
)

func mustGraph() *graph.Graph {
	gr, err := graph.NewRoot("", graph.Options{Snapshots: true})
	if err != nil {
		panic(err.Error())
	}
	return gr
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// Set declares the caller's affinity for to in the contest. Zero removes it.
func Set(cur realm, to address, weight int) {
	// audit current_guard: safe, cur is this crossing function's own parameter,
	// which the runtime makes current on entry (gno AGENTS.md, interrealm).
	_, err := g.Set("", cur.Previous().Address(), to, weight, runtime.ChainHeight())
	must(err)
}

// Close ends the current round: its standings are pinned as they are now.
// Anyone may call it, once RoundBlocks have passed since the last close.
// Dropping the oldest pin frees the nodes only it kept alive, and the chain
// refunds their deposit to whoever signs the Close (measured, DESIGN.md):
// the closer is paid for the housekeeping, out of what earlier writers locked.
func Close(cur realm) {
	h := runtime.ChainHeight()
	if closed > 0 && h < lastClose+RoundBlocks {
		panic("the round runs until block " + strconv.FormatInt(lastClose+RoundBlocks, 10))
	}
	if len(rounds) == Keep {
		must(g.DropSnapshot(rounds[0]))
		rounds = rounds[1:]
	}
	id, err := g.Snapshot()
	must(err)
	rounds = append(rounds, id)
	closed++
	lastClose = h
}

// Round is the standings at the close of round n, or false once it has been
// dropped (only the last Keep rounds stay) or before it closes.
func Round(n int) (abi.Reader, bool) {
	i := len(rounds) - (closed - n) - 1
	if n < 1 || n > closed || i < 0 {
		return nil, false
	}
	v, err := g.SnapshotView(rounds[i])
	if err != nil {
		return nil, false
	}
	return v, true
}

// Live is the contest graph as it is now.
func Live() abi.Reader { return g.View() }

// Render is the home page, or ":<address>" comparing that address at the
// close of the last round and now.
func Render(path string) string {
	if path == "" {
		return md.H1("A contest, in rounds") +
			"Declare affinities here; anyone closes a round once " + strconv.Itoa(RoundBlocks) +
			" blocks have passed, and its standings are pinned. Rounds closed: " + strconv.Itoa(closed) +
			". Append " + md.InlineCode(":<address>") + " to compare an address at the last close and now.\n\n" +
			ui.Action("Declare an affinity", "Set", "to", "", "weight", "50") + " · " +
			ui.Action("Close the round", "Close") + "\n"
	}
	a := address(path)
	if !graph.ValidAddress(a) {
		return md.H1("Not found") + "No such address: " + ui.Inline(path) + "\n"
	}
	last, ok := Round(closed)
	if !ok {
		return md.H1("Contest standing of "+ui.Addr(a)) + ui.Empty("No round has closed yet.")
	}
	live := Live()
	t := ui.NewTable("with", "mutual at round "+strconv.Itoa(closed), "mutual now")
	for _, e := range live.Out("", a, 10) {
		t.Row(ui.Addr(e.To), strconv.Itoa(last.Mutual("", a, e.To)), strconv.Itoa(live.Mutual("", a, e.To)))
	}
	return md.H1("Contest standing of "+ui.Addr(a)) + t.OrEmpty("No declarations.") + "\n"
}
