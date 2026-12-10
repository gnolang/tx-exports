// Package gen1 is the canonical affinity graph, first generation: a web
// of AFFINITY, not of trust, that any realm can read instantly, attach its own
// scoped copy to, or succeed.
//
// People declare how they feel about each other (-100..100, per scope), and
// only what is mutual counts: discovery walks mutual ties two hops out,
// clusters form by local modularity moves over them, both weighing a tie less
// as it ages, and a match list of MatchSlots fills by incremental deferred
// acceptance. A declaration can also stay private until the person it is for
// answers it (private.gno). Everything is in the graph package; this realm
// wires it to the chain and decides who may do what.
//
// # Reading it, from another realm
//
//	r := gen1.Reader()        // an affinity.Reader, read-only
//	r.Suggest("", addr, 5)        // people addr may like
//
// # Building on it
//
// Two ways, each tested (DESIGN.md beside the affinity package):
//
//   - FOLLOW: graph.NewChild("yours:", gen1.Reader(), graph.Options{})
//     reads every scope outside "yours:" live from here and owns "yours:"
//     outright.
//   - EXTEND: the owner registers a richer successor with AllowExtension;
//     that realm then writes base edges here on behalf of the transaction's
//     signer, so this realm and everything reading it stay current.
//
// No snapshots: the graph sits on a B+ tree, about 4.4x cheaper per row
// than the copy-on-write tree a snapshot needs. A realm that wants the graph
// as it was copies the rows it needs (examples/snapshot runs its own
// snapshotting graph), or reads a frozen generation, whose rows never change
// (its suggestions still age: decay is computed when read).
//
// And the owner's two exits: Pause(heir), after which the heir may only
// migrate rows and register its own Reader for everyone who follows this
// one (SetHeirReader, HeirReader), and Freeze(), after which nobody writes
// anything, ever.
package gen1

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v2"
	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v2"
	"gno.land/p/nt/ownable/v0"
)

var (
	g = mustGraph()

	// owner holds the lifecycle powers: pause, resume, freeze, register a
	// successor. It is set to the deployer in init, and kept
	// unexported: an exported *Ownable is a mutation handle on it.
	owner *ownable.Ownable

	// extension is the one realm allowed to write on the signer's behalf.
	extension string

	// heirReader is the heir's live graph, registered by the heir itself
	// while this one is paused: where followers move (graph.Reparent) and
	// where generation 2 reads once the rows leave.
	heirReader graph.View
	hasHeir    bool
)

func mustGraph() *graph.Graph {
	gr, err := graph.NewRoot("", graph.Options{})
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

// caller is the realm that called us. No cur.IsCurrent() guard: the runtime
// makes cur the current realm on entry, so it is always true here (gno's
// AGENTS.md, interrealm section).
func caller(cur realm) realm {
	// audit current_guard: safe, cur is this crossing function's own parameter,
	// which the runtime makes current on entry (gno AGENTS.md, interrealm).
	return cur.Previous()
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// Events. Everything the graph derives can be rebuilt from them alone:
//
//	AffinitySet  from to scope weight via    via is the extension path, or ""
//	Matched      a b scope score via
//	Unmatched    a b scope reason via        a lost b; reason: unmatch, dissolved, bumped
//	Relabeled    addr scope label
//	Extension, Paused, Frozen, Migrated, HeirReader: the lifecycle

func emitChange(scope string, ch graph.Change, via string) {
	for _, u := range ch.Unmatched {
		emitUnmatched(scope, u.A, u.B, "dissolved", via)
	}
	emitLabels(scope, ch.Relabeled)
}

func emitUnmatched(scope string, a, b address, reason, via string) {
	chain.Emit("Unmatched", "a", a.String(), "b", b.String(), "scope", scope, "reason", reason, "via", via)
}

func emitLabels(scope string, who []address) {
	for _, a := range who {
		chain.Emit("Relabeled", "addr", a.String(), "scope", scope, "label", g.Cluster(scope, a).String())
	}
}

func write(scope string, from, to address, weight int, via string) {
	ch, err := g.Set(scope, from, to, weight, runtime.ChainHeight())
	must(err)
	if !ch.Changed {
		return // removing an edge that never existed: nothing to announce
	}
	chain.Emit("AffinitySet", "from", from.String(), "to", to.String(), "scope", scope,
		"weight", strconv.Itoa(weight), "via", via)
	emitChange(scope, ch, via)
}

// Set declares the caller's affinity for to in scope, -100..100. Zero removes
// it; a negative weight keeps to away from every suggestion, cluster and
// match involving the caller.
func Set(cur realm, scope string, to address, weight int) {
	write(scope, caller(cur).Address(), to, weight, "")
}

// Remove withdraws the caller's affinity for to in scope.
func Remove(cur realm, scope string, to address) {
	write(scope, caller(cur).Address(), to, 0, "")
}

// Propose asks to match the caller with to. Accepted when both have a free
// slot or a weakest match this pair's mutual affinity beats; the displaced
// match is dissolved. Refused, with the reason, otherwise.
func Propose(cur realm, scope string, to address) {
	propose(scope, caller(cur).Address(), to, "")
}

func propose(scope string, from, to address, via string) {
	out, err := g.Propose(scope, from, to, runtime.ChainHeight())
	must(err)
	for _, u := range out.Bumped {
		emitUnmatched(scope, u.A, u.B, "bumped", via)
	}
	chain.Emit("Matched", "a", from.String(), "b", to.String(), "scope", scope,
		"score", strconv.Itoa(out.Score), "via", via)
}

// Unmatch dissolves the caller's match with other.
func Unmatch(cur realm, scope string, other address) {
	unmatch(scope, caller(cur).Address(), other, "")
}

func unmatch(scope string, a, b address, via string) {
	must(g.Unmatch(scope, a, b))
	emitUnmatched(scope, a, b, "unmatch", via)
}

// Refresh recomputes the caller's cluster label from their ties' current
// labels, without writing an edge.
func Refresh(cur realm, scope string) {
	ch, err := g.Refresh(scope, caller(cur).Address(), runtime.ChainHeight())
	must(err)
	emitLabels(scope, ch.Relabeled)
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
func ExtSet(cur realm, scope string, to address, weight int) {
	write(scope, signer(cur), to, weight, extension)
}

// ExtPropose is Propose, called by the registered extension for the signer.
func ExtPropose(cur realm, scope string, to address) {
	propose(scope, signer(cur), to, extension)
}

// ExtUnmatch is Unmatch, called by the registered extension for the signer.
func ExtUnmatch(cur realm, scope string, other address) {
	unmatch(scope, signer(cur), other, extension)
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

// Pause stops every write, for good, and names heir, a realm path, as the
// one realm that may migrate rows. There is no way back to live: an heir
// may start taking writes on its own graph the moment it is named, and a
// parent that changed after that would have its later writes shadowed by the
// heir's older copies (round-4 review). Calling Pause again names another
// heir, only while the first has neither migrated a row nor registered its
// reader; the data never becomes writable in between.
func Pause(cur realm, heir string) {
	assertOwner(cur)
	if g.State() == lineage.Paused {
		if g.HeirActed() || hasHeir {
			panic("the heir " + g.Heir() + " has already acted: it cannot be replaced")
		}
		must(g.Resume()) // re-designation: Resume and Pause in one call
	}
	must(g.Pause(heir))
	chain.Emit("Paused", "heir", heir)
}

// Freeze makes the graph immutable forever. Nobody writes again, the owner
// included, and any number of realms may build on it.
func Freeze(cur realm) {
	assertOwner(cur)
	must(g.Freeze())
	chain.Emit("Frozen")
}

// The heir's one power: migrate. There is no Free here: freeing a single row
// would leave its twin index row and the other side's copy of the weight
// behind, and Migrate already returns each row's deposit to the signer.

func heirPath(cur realm) string {
	return caller(cur).PkgPath()
}

// Migrate hands the heir up to n rows (lineage.MaxMigrate at most) and
// deletes them here, in the same call. The heir stores what it receives.
func Migrate(cur realm, n int) []lineage.Entry {
	entries, err := g.Migrate(heirPath(cur), n)
	must(err)
	chain.Emit("Migrated", "to", heirPath(cur), "rows", strconv.Itoa(len(entries)))
	return entries
}

// SetHeirReader registers r, the heir's own live graph, as where this one's
// readers go next. Only the heir named by Pause may call it, from its own
// realm, only while this graph is paused, and only once: a second heir graph
// would strand every follower that already moved to the first. r must be the
// View of a graph built with graph.Options{Heir: true} directly over
// Reader() (View.HeirOf), so nothing but the heir's own graph is ever
// registered. A follower then moves with graph.Reparent(HeirReader()), and
// generation 2 reads it. The heir realm must be public: this realm keeps a
// reference to its graph, which gno refuses for a private realm's object.
//
//gnovet:ignore uncallable-crossing-arg only the heir realm calls this, from its own code, passing its graph's View; no wallet ever should
func SetHeirReader(cur realm, r graph.View) {
	path := heirPath(cur)
	if g.State() != lineage.Paused || path != g.Heir() {
		panic("unauthorized: only the heir of a paused graph registers its reader (" + path + " is not it)")
	}
	if hasHeir {
		panic("the heir reader is registered already, and followers may have moved to it")
	}
	if !r.HeirOf(g.View()) {
		panic("not an heir: register the View of a graph built with graph.Options{Heir: true} over gen1.Reader()")
	}
	heirReader, hasHeir = r, true
	chain.Emit("HeirReader", "heir", path)
}

// HeirReader is the heir's live graph, once the heir registered it: what a
// follower reparents onto. false while there is none.
func HeirReader() (graph.View, bool) { return heirReader, hasHeir }

// Reads. None takes a realm token: a read is borrowed, costs no transaction,
// and answers the same whoever asks.

// Reader is the live, read-only graph, for any realm: an affinity.Reader,
// returned as its concrete graph.View so graph.NewChild takes it as is.
func Reader() graph.View { return g.View() }

var _ abi.Reader = graph.View{}

// State is "live", "paused" or "frozen".
func State() string { return g.State().String() }

// Heir is the realm named by Pause, or "".
func Heir() string { return g.Heir() }

// Extension is the registered successor, or "".
func Extension() string { return extension }

// Rows is how many rows this realm stores.
func Rows() int { return g.LocalSize() }
