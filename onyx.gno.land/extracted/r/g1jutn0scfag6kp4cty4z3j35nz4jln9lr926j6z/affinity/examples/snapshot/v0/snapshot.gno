// Package snapshot is a contest that pins the affinity graph at its start:
// the scores it shows are the graph as it was when the contest opened, and
// nothing anybody declares afterwards can move them.
//
// The pin is kept INSIDE the first generation (Snapshot, then
// SnapshotReader(id)), not in this realm. That is the form that never
// depends on whether one realm may hold another realm's copy-on-write nodes;
// DESIGN.md beside the affinity package records what was measured about the
// other form. Pinning costs O(1): the snapshot shares every node with the
// live graph until the live graph is written again.
package snapshot

import (
	"strconv"

	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
	v1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
)

// pin is the id of the snapshot taken when this realm was deployed.
var pin int

func init(cur realm) {
	pin = v1.Snapshot(cross(cur))
}

// Pin is the snapshot id this contest scores against.
func Pin() int { return pin }

// AtStart is the graph as it was when the contest opened.
func AtStart() abi.Reader { return v1.SnapshotReader(pin) }

// Render is the home page, or ":<address>" comparing the pinned and live
// graphs for that address.
func Render(path string) string {
	if path == "" {
		return md.H1("A contest, pinned at its start") +
			"Scores here come from snapshot " + md.InlineCode("#"+strconv.Itoa(pin)) +
			" of generation 1, taken when this realm was deployed. Append " +
			md.InlineCode(":<address>") + " to compare an address at the start and now.\n"
	}
	a := address(path)
	if !a.IsValid() {
		return md.H1("Not found") + "No such address: " + ui.Inline(path) + "\n"
	}
	start, live := AtStart(), v1.Reader()
	t := ui.NewTable("with", "mutual at the start", "mutual now")
	for _, e := range live.Out("", a, 10) {
		t.Row(ui.Addr(e.To), strconv.Itoa(start.Mutual("", a, e.To)), strconv.Itoa(live.Mutual("", a, e.To)))
	}
	return md.H1("Contest standing of "+ui.Addr(a)) + t.OrEmpty("No declarations.") + "\n"
}
