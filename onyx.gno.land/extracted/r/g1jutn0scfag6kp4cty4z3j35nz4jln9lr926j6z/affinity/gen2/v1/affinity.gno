// Package gen2 is the canonical affinity graph, second generation: the
// RICHER successor that never takes over.
//
// The first generation keeps running and keeps owning every edge. This realm
// owns only what the first one lacks, per-edge context tags and a per-person
// profile, in its own lineage map keyed like the first one's rows, and writes
// every base field THROUGH to it: the first generation registered this realm
// with AllowExtension, so a Set here is a Set there, attributed to the
// signer. Every consumer of the first generation sees the edge at once,
// whether or not it has ever heard of this one.
//
// Reader() is a rich.Reader: the first generation's live graph joined with
// this realm's fields. A consumer of the plain affinity.Reader takes it
// unchanged; one that knows about rich.Reader gets the tags and profiles too.
//
// # When generation 1 retires
//
// Paused or frozen, generation 1 takes no edge, so neither does this realm:
// Set, Remove, Propose and Unmatch are refused with the reason and, for a
// pause, the heir to write to instead. Profiles are this realm's own and stay
// writable. Reads keep working: once generation 1's heir registers its
// reader there (gen1.SetHeirReader), Reader() reads edges from the heir, so
// tags and profiles keep showing while the rows migrate.
//
// # Its own exit
//
// The same lifecycle as generation 1, for the rows it owns: the owner (the
// deployer) may Pause(heir), for good, after which that heir may only Migrate
// this realm's tag and profile rows and register where they went
// (SetHeirExt), so Reader() keeps showing them; or Freeze for good.
package gen2

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v2"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/rich/v1"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v2"
	"gno.land/p/nt/ownable/v0"
	gen1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/gen1/v1"
)

var (
	// ext holds what the first generation does not: tags and profiles.
	ext = lineage.New()

	// owner holds the lifecycle powers over ext, set to the deployer in init
	// and kept unexported: an exported *Ownable is a mutation handle on it.
	owner *ownable.Ownable

	// heirExt is where this realm's heir keeps the rows it migrated, once
	// it registered it: Reader() joins it in, so tags and profiles survive.
	heirExt    lineage.Reader
	hasHeirExt bool
)

// fallbackOwner owns the realm when init runs with no transaction around it,
// which happens under gno test and in filetests only. On a chain init always
// runs inside the MsgAddPackage, whose signer becomes the owner.
const fallbackOwner address = "g1manfred47kzduec920z88wfr64ylksmdcedlf5" // @moul

// init makes whoever deployed this realm its owner: the one moment the
// transaction signer names the deployer and nobody else (generation 1's init
// says why that is not a phishing vector there).
func init() {
	deployer := unsafe.OriginCaller()
	if deployer == "" {
		deployer = fallbackOwner
	}
	owner = ownable.NewWithAddress(deployer)
}

// user is the wallet that called us. Only a wallet: the first generation
// attributes a forwarded write to the transaction's signer, which is only
// guaranteed to be our caller when nothing stands between them. A realm
// calling this one is refused, so no realm can make a user write here, or
// there, without that user calling this realm themselves.
func user(cur realm) address {
	prev := caller(cur)
	if !prev.IsUserCall() {
		panic("call affinity generation 2 straight from a wallet: it writes to generation 1 as the signer, so no realm may stand in between")
	}
	return prev.Address()
}

// caller is the realm that called us. No cur.IsCurrent() guard: the runtime
// makes cur the current realm on entry (gno's AGENTS.md, interrealm section).
func caller(cur realm) realm {
	// audit current_guard: safe, cur is the crossing function's own parameter,
	// which the runtime makes current on entry (gno AGENTS.md, interrealm).
	return cur.Previous()
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// baseOpen refuses a base write while generation 1 is not live, saying where
// to go instead, so the user never gets a bare lineage error from deeper down.
func baseOpen() {
	switch gen1.State() {
	case "live":
		return
	case "paused":
		if _, ok := gen1.HeirReader(); ok {
			panic("affinity generation 1 is paused and handed over to " + gen1.Heir() +
				": declare edges there; generation 2 keeps serving reads and profiles")
		}
		panic("affinity generation 1 is paused; its heir " + gen1.Heir() +
			" has not taken over yet; generation 2 keeps serving reads and profiles")
	default:
		panic("affinity generation 1 is " + gen1.State() +
			": nobody declares edges there again; generation 2 keeps serving reads and profiles")
	}
}

// extOpen refuses a write to this realm's own rows while it is retiring.
func extOpen() {
	if s := ext.State(); s != lineage.Live {
		heir := ""
		if ext.Heir() != "" {
			heir = " and hands over to " + ext.Heir()
		}
		panic("affinity generation 2 is " + s.String() + heir + ": its tags and profiles are read-only")
	}
}

// Set declares the caller's affinity for to in generation 1, and attaches
// tags (comma separated, a-z 0-9 -, at most graph.MaxTags) here. Zero
// removes the edge and its tags.
func Set(cur realm, scope string, to address, weight int, tags string) {
	from := user(cur)
	baseOpen()
	extOpen()
	words, err := graph.ParseWords(tags, graph.MaxTags, graph.MaxTagLen)
	must(err)
	gen1.ExtSet(cross(cur), scope, to, weight)

	k := graph.EdgeKey(scope, from, to)
	if weight == 0 || len(words) == 0 {
		removed, err := ext.Delete(k)
		must(err)
		if removed {
			chain.Emit("TagsSet", "from", from.String(), "to", to.String(), "scope", scope, "tags", "")
		}
		return
	}
	e, _ := gen1.Reader().Edge(scope, from, to)
	must(ext.Set(k, graph.EncodeTags(e.Height, e.Weight, words)))
	chain.Emit("TagsSet", "from", from.String(), "to", to.String(), "scope", scope,
		"tags", strings.Join(words, ","))
}

// Remove withdraws the caller's affinity for to, in generation 1, and its
// tags here.
func Remove(cur realm, scope string, to address) {
	Set(cur, scope, to, 0, "")
}

// Propose asks generation 1 to match the caller with to.
func Propose(cur realm, scope string, to address) {
	user(cur)
	baseOpen()
	gen1.ExtPropose(cross(cur), scope, to)
}

// Unmatch dissolves the caller's match with other, in generation 1.
func Unmatch(cur realm, scope string, other address) {
	user(cur)
	baseOpen()
	gen1.ExtUnmatch(cross(cur), scope, other)
}

// SetProfile stores the caller's interests (comma separated, a-z 0-9 -, at
// most graph.MaxInterests) and a short bio (graph.MaxBio bytes, any text,
// escaped wherever it is shown). A profile is this realm's own row, so it
// stays writable when generation 1 retires.
func SetProfile(cur realm, interests, bio string) {
	who := user(cur)
	extOpen()
	raw, err := graph.EncodeProfile(interests, bio)
	must(err)
	must(ext.Set(graph.ProfileKey(who), raw))
	chain.Emit("ProfileSet", "addr", who.String())
}

// ClearProfile deletes the caller's profile, returning its storage deposit.
func ClearProfile(cur realm) {
	who := user(cur)
	extOpen()
	removed, err := ext.Delete(graph.ProfileKey(who))
	must(err)
	if removed {
		chain.Emit("ProfileCleared", "addr", who.String())
	}
}

// Owner powers, over this realm's own rows. Events: Paused, Resumed, Frozen,
// Migrated, with generation 1's attributes.

// Owner is who holds the lifecycle powers.
func Owner() address { return owner.Owner() }

// TransferOwnership hands the lifecycle powers to newOwner.
func TransferOwnership(cur realm, newOwner address) {
	caller(cur)
	must(owner.TransferOwnership(0, cur, newOwner))
}

func assertOwner(cur realm) {
	if !owner.OwnedBy(caller(cur).Address()) {
		panic("unauthorized: only the owner may do this")
	}
}

// Pause stops every write here, for good, and names heir, a realm path, as
// the one realm that may migrate this realm's tag and profile rows. Calling
// it again names another heir, only while the first has neither migrated a
// row nor registered its map (generation 1's Pause says why there is no
// Resume).
func Pause(cur realm, heir string) {
	assertOwner(cur)
	if ext.State() == lineage.Paused {
		if ext.HeirActed() || hasHeirExt {
			panic("the heir " + ext.Heir() + " has already acted: it cannot be replaced")
		}
		must(ext.Resume()) // re-designation: Resume and Pause in one call
	}
	must(ext.Pause(heir))
	chain.Emit("Paused", "heir", heir)
}

// Freeze makes this realm's rows immutable forever.
func Freeze(cur realm) {
	assertOwner(cur)
	must(ext.Freeze())
	chain.Emit("Frozen")
}

// Migrate hands the heir up to n of this realm's rows (lineage.MaxMigrate at
// most) and deletes them here, in the same call: tag rows keyed like
// generation 1's edges, and profile rows. The heir stores what it receives
// (lineage.Map.Absorb) in the same transaction.
func Migrate(cur realm, n int) []lineage.Entry {
	path := caller(cur).PkgPath()
	entries, err := ext.Migrate(path, n)
	must(err)
	chain.Emit("Migrated", "to", path, "rows", strconv.Itoa(len(entries)))
	return entries
}

// SetHeirExt registers r, the map where this realm's heir keeps the rows it
// migrated, so Reader() and the pages keep showing tags and profiles after
// they leave. Only the heir named by Pause, from its own realm, once. r is
// read instead of this realm's map once every row has left (mid-migration a
// tag may be missing for the few blocks the batches take); the heir is the
// realm the owner chose, which is the whole check (a lineage map carries no
// proof of where its rows came from). The heir realm must be public.
//
//gnovet:ignore uncallable-crossing-arg only the heir realm calls this, from its own code, passing its map's View; no wallet ever should
func SetHeirExt(cur realm, r lineage.Reader) {
	path := caller(cur).PkgPath()
	if ext.State() != lineage.Paused || path != ext.Heir() {
		panic("unauthorized: only the heir of a paused generation 2 registers its map (" + path + " is not it)")
	}
	if hasHeirExt || r == nil {
		panic("the heir map is registered already, or nil")
	}
	heirExt, hasHeirExt = r, true
	chain.Emit("HeirReader", "heir", path)
}

// Reads.

// Reader is the base graph joined with this realm's fields: a rich.Reader,
// returned as its concrete graph.Rich. The base is generation 1, or its heir
// once the heir registered its reader there; the fields are this realm's,
// then, once all of them migrated, its own heir's map if registered.
func Reader() graph.Rich { return joined() }

var _ rich.Reader = graph.Rich{}

func joined() graph.Rich {
	if hasHeirExt && ext.LocalSize() == 0 {
		return graph.Enrich(base(), heirExt)
	}
	return graph.Enrich(base(), ext.View())
}

// base is where edges are read: generation 1's heir once it has registered
// (gen1 checked it is an heir built over generation 1, so it reads the same
// rows before, during and after the migration), generation 1 until then.
func base() graph.View {
	if v, ok := gen1.HeirReader(); ok {
		return v
	}
	return gen1.Reader()
}

// State is "live", "paused" or "frozen": this realm's own rows.
func State() string { return ext.State().String() }

// Heir is the realm named by Pause, or "".
func Heir() string { return ext.Heir() }

// Rows is how many rows this realm stores itself: tags and profiles only.
func Rows() int { return ext.LocalSize() }
