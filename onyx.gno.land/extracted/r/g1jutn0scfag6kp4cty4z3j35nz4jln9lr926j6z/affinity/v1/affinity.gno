// Package affinity is the canonical affinity graph, first generation: a web
// of AFFINITY, not of trust, that any realm can read instantly, attach its own
// scoped copy to, or succeed.
//
// People declare how they feel about each other (-100..100, per scope), and
// only what is mutual counts: discovery walks mutual ties two hops out,
// clusters form by label propagation over them, and a match list of
// MatchSlots fills by incremental deferred acceptance. Everything is in the
// graph package; this realm wires it to the chain and decides who may do what.
//
// # Reading it, from another realm
//
//	r := affinity.Reader()        // an affinity.Reader, read-only
//	r.Suggest("", addr, 5)        // people addr may like
//
// # Building on it
//
// Three ways, each tested (DESIGN.md beside the affinity package):
//
//   - FOLLOW: graph.NewGraph("yours:", affinity.Reader(), lineage.Follow)
//     inherits every edge as it is written and adds your own.
//   - SNAPSHOT: Snapshot() pins the graph; SnapshotReader(id) reads the pin.
//   - EXTEND: the owner registers a richer successor with AllowExtension;
//     that realm then writes base edges here on behalf of the transaction's
//     signer, so this realm and everything reading it stay current.
//
// And the owner's two exits: Pause(heir), after which the heir may only free
// and migrate rows, and Freeze(), after which nobody writes anything, ever.
package affinity

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v0"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v0"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v0"
	"gno.land/p/nt/ownable/v0"
)

var (
	g = mustGraph()

	// owner holds the lifecycle powers: pause, resume, freeze, register a
	// successor, drop a snapshot. It is set to the deployer in init, and kept
	// unexported: an exported *Ownable is a mutation handle on it.
	owner *ownable.Ownable

	// extension is the one realm allowed to write on the signer's behalf.
	extension string
)

func mustGraph() *graph.Graph {
	gr, err := graph.NewGraph("", nil, lineage.Root)
	if err != nil {
		panic(err.Error())
	}
	return gr
}

// fallbackOwner owns the realm when init runs with no transaction around it,
// which happens under gno test and in filetests only (measured: OriginCaller
// is empty there). On a chain init always runs inside the MsgAddPackage.
const fallbackOwner address = "g1manfred47kzduec920z88wfr64ylksmdcedlf5" // @moul

// init makes whoever deployed this realm its owner. init runs once, inside
// the MsgAddPackage transaction, so the signer is the deployer and nobody
// else: the one moment OriginCaller is an identity rather than a phishing
// vector. Not hardcoded, so the same source owns itself on every chain it is
// published to (on a testnet the deployer is not the mainnet namespace owner).
func init() {
	deployer := unsafe.OriginCaller()
	if deployer == "" {
		deployer = fallbackOwner
	}
	owner = ownable.NewWithAddress(deployer)
}

// Owner is who holds the lifecycle powers.
func Owner() address { return owner.Owner() }

// TransferOwnership hands the lifecycle powers to newOwner.
func TransferOwnership(cur realm, newOwner address) {
	caller(cur)
	must(owner.TransferOwnership(0, cur, newOwner))
}

// caller is the frame that called us, checked the one safe way.
func caller(cur realm) realm {
	if !cur.IsCurrent() {
		panic("spoofed realm: cur is not the live crossing frame")
	}
	return cur.Previous()
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func emitEdge(event string, from, to address, scope string, weight int) {
	chain.Emit(event, "from", from.String(), "to", to.String(), "scope", scope,
		"weight", strconv.Itoa(weight))
}

// Set declares the caller's affinity for to in scope, -100..100. Zero removes
// it; a negative weight keeps to away from every suggestion, cluster and
// match involving the caller.
func Set(cur realm, to address, scope string, weight int) {
	from := caller(cur).Address()
	must(g.Set(scope, from, to, weight, runtime.ChainHeight()))
	emitEdge("AffinitySet", from, to, scope, weight)
}

// Remove withdraws the caller's affinity for to in scope.
func Remove(cur realm, to address, scope string) {
	from := caller(cur).Address()
	must(g.Remove(scope, from, to, runtime.ChainHeight()))
	emitEdge("AffinitySet", from, to, scope, 0)
}

// Propose asks to match the caller with to. Accepted when both have a free
// slot or a weakest match this pair's mutual affinity beats; the displaced
// match is dissolved. Refused, with the reason, otherwise.
func Propose(cur realm, to address, scope string) {
	propose(caller(cur).Address(), to, scope)
}

func propose(from, to address, scope string) {
	out, err := g.Propose(scope, from, to, runtime.ChainHeight())
	must(err)
	chain.Emit("Matched", "a", from.String(), "b", to.String(), "scope", scope,
		"bumped", strconv.Itoa(len(out.Bumped)))
}

// Unmatch dissolves the caller's match with other.
func Unmatch(cur realm, other address, scope string) {
	must(g.Unmatch(scope, caller(cur).Address(), other))
}

// Refresh recomputes the caller's cluster label from their ties' current
// labels, without writing an edge.
func Refresh(cur realm, scope string) {
	must(g.Refresh(scope, caller(cur).Address()))
}

// Snapshot pins the graph as it is now and returns the pin's id, for
// SnapshotReader. Anyone may pin, up to lineage.MaxSnapshots at once.
func Snapshot(cur realm) int {
	caller(cur)
	id, err := g.Snapshot()
	must(err)
	chain.Emit("Snapshot", "id", strconv.Itoa(id))
	return id
}

// Extension writes: the registered successor forwards its users' writes.

// signer is the address an extension write is attributed to.
//
// OriginCaller is the transaction signer, and using it as an identity is the
// classic confused deputy: any realm the user calls could act as them. It is
// acceptable here for exactly three reasons, all required:
//
//  1. Only the ONE realm the owner registered with AllowExtension reaches
//     this, checked off the crossing frame, so no other realm can.
//  2. That realm's code was read before it was registered, and it refuses any
//     call that did not come straight from a user (IsUserCall), so the signer
//     is precisely the person who called it.
//  3. The only thing attributed is the signer's OWN edge. There is no
//     address parameter: an extension can never write for anybody else.
func signer(cur realm) address {
	prev := caller(cur)
	if extension == "" || prev.PkgPath() != extension {
		panic("unauthorized: " + prev.PkgPath() + " is not the registered extension")
	}
	return unsafe.OriginCaller()
}

// ExtSet is Set, called by the registered extension for the signer.
func ExtSet(cur realm, to address, scope string, weight int) {
	from := signer(cur)
	must(g.Set(scope, from, to, weight, runtime.ChainHeight()))
	emitEdge("AffinitySet", from, to, scope, weight)
}

// ExtPropose is Propose, called by the registered extension for the signer.
func ExtPropose(cur realm, to address, scope string) {
	propose(signer(cur), to, scope)
}

// ExtUnmatch is Unmatch, called by the registered extension for the signer.
func ExtUnmatch(cur realm, other address, scope string) {
	must(g.Unmatch(scope, signer(cur), other))
}

// Owner powers.

func assertOwner(cur realm) {
	if !owner.OwnedBy(caller(cur).Address()) {
		panic("unauthorized: only the owner may do this")
	}
}

// AllowExtension registers the realm path of a richer successor allowed to
// write base edges here for its users. "" revokes it.
func AllowExtension(cur realm, realmPath string) {
	assertOwner(cur)
	extension = realmPath
	chain.Emit("Extension", "path", realmPath)
}

// Pause stops every write and names heir, a realm path, as the one realm that
// may free and migrate rows. Resume undoes it until the heir has acted.
func Pause(cur realm, heir string) {
	assertOwner(cur)
	must(g.Pause(heir))
	chain.Emit("Paused", "heir", heir)
}

// Resume reopens a paused graph, while the heir has taken nothing yet.
func Resume(cur realm) {
	assertOwner(cur)
	must(g.Resume())
	chain.Emit("Resumed")
}

// Freeze makes the graph immutable forever. Nobody writes again, the owner
// included, and any number of realms may build on it.
func Freeze(cur realm) {
	assertOwner(cur)
	must(g.Freeze())
	chain.Emit("Frozen")
}

// DropSnapshot releases a pin.
func DropSnapshot(cur realm, id int) {
	assertOwner(cur)
	must(g.DropSnapshot(id))
}

// Heir powers: free and migrate, nothing else.

func heirPath(cur realm) string {
	return caller(cur).PkgPath()
}

// Free deletes one row on the heir's behalf, returning its storage deposit.
func Free(cur realm, key string) {
	must(g.Free(heirPath(cur), key))
}

// Migrate hands the heir up to n rows (lineage.MaxMigrate at most) and
// deletes them here, in the same call. The heir stores what it receives.
func Migrate(cur realm, n int) []lineage.Entry {
	entries, err := g.Migrate(heirPath(cur), n)
	must(err)
	chain.Emit("Migrated", "to", heirPath(cur), "rows", strconv.Itoa(len(entries)))
	return entries
}

// Reads. None takes a realm token: a read is borrowed, costs no transaction,
// and answers the same whoever asks.

// Reader is the live, read-only graph, for any realm.
func Reader() abi.Reader { return g.View() }

// SnapshotReader reads a pin, or returns nil when there is no such pin.
func SnapshotReader(id int) abi.Reader {
	v, err := g.SnapshotView(id)
	if err != nil {
		return nil
	}
	return v
}

// State is "live", "paused" or "frozen".
func State() string { return g.State().String() }

// Heir is the realm named by Pause, or "".
func Heir() string { return g.Heir() }

// Extension is the registered successor, or "".
func Extension() string { return extension }

// Rows is how many rows this realm stores.
func Rows() int { return g.LocalSize() }
