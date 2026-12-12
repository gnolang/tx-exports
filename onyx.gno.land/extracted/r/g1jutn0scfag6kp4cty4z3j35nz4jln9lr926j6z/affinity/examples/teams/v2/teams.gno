// Package teams is a hackathon team builder on the affinity graph: one realm
// that imports the canonical graph, runs its own copy over the "hackathon:"
// scope, and turns who-likes-whom into proposed teams.
//
// Participants Join, declare in the hackathon scope whom they would like to
// build with (Set), and may lock a pairing in with Propose, the graph's
// incremental matching. Teams() then proposes groups of at most TeamSize with
// p/moul/affinity/teams: matched pairs and ties of mutual 50 or more sit
// together, weaker ties only decide seating, a pair's affinity being its
// mutual in the hackathon scope or else its global one, and two people never
// share a team when either keeps the other away, in the hackathon scope or in
// the global graph it reads through.
//
// It owns "hackathon:" (generation 1 accepts any scope, so anybody could
// write rows there; this graph hides them) and reads every other scope of
// generation 1 live. The hackathon scope's clusters weigh a tie half after a
// week (HalfLife), not the graph's default 90 days; the affinities Build
// reads are the weights as declared, and a new round (NewRound) starts from
// an empty roster.
//
// The organizer, its deployer, may Kick a participant and start a NewRound,
// so a roster filled by strangers can be cleaned. When generation 1 is
// paused and its heir registered, anybody calls Reparent. Private: it is a
// demo that nothing imports, so a fix redeploys it in place. Map of the
// chain: ../../README.md.
package teams

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v2"
	builder "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/teams/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
	gen1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/gen1/v1"
)

const (
	// Scope is the one scope this realm writes.
	Scope = "hackathon:"
	// TeamSize is the most people a proposed team holds.
	TeamSize = 4
	// MaxPeople bounds the participants, and with them Teams(): the builder
	// compares groups pairwise, and counts its own builder.MaxPeople at most.
	MaxPeople = builder.MaxPeople
	// HalfLife is a week at 3 s a block, for the hackathon scope's clusters.
	HalfLife = 201600

	// fallbackOrganizer organizes when init runs with no transaction around
	// it, which only happens under gno test (gen1 does the same).
	fallbackOrganizer address = "g1manfred47kzduec920z88wfr64ylksmdcedlf5" // @moul
)

var (
	g         = mustGraph()
	people    []address // participants, in join order
	organizer address
)

// init makes the deployer the organizer: init runs inside the MsgAddPackage,
// the one moment OriginCaller names nobody but its signer (DESIGN.md, "What
// stays from chain/runtime/unsafe").
func init() {
	organizer = unsafe.OriginCaller()
	if organizer == "" {
		organizer = fallbackOrganizer
	}
}

// Organizer may kick participants and start a new round.
func Organizer() address { return organizer }

func mustOrganize(cur realm) {
	if caller(cur) != organizer {
		panic("only the organizer may do this")
	}
}

// Kick removes who from the participants; organizer only. What they
// declared stays in the graph, and stops counting for teams.
func Kick(cur realm, who address) {
	mustOrganize(cur)
	if !remove(who) {
		panic(who.String() + " has not joined")
	}
	chain.Emit("Kicked", "addr", who.String())
}

// NewRound empties the roster for the next hackathon; organizer only. The
// graph keeps every tie: the next round's people declare again, or not.
func NewRound(cur realm) {
	mustOrganize(cur)
	people = nil
	chain.Emit("NewRound")
}

// Reparent moves this graph from generation 1, paused, onto the heir it
// registered, like examples/scoped: without it the global vetoes Build
// honours would leave with the migration. Anybody may call it;
// graph.Reparent checks the heir relation.
func Reparent(cur realm) {
	caller(cur)
	next, ok := gen1.HeirReader()
	if !ok {
		panic("generation 1 has no registered heir reader to move to")
	}
	must(g.Reparent(next))
	chain.Emit("Reparented", "heir", gen1.Heir())
}

// remove drops a from the roster into a fresh slice of the exact size, so
// the old array and its deposit are released (gnovet slice-inplace-remove).
func remove(a address) bool {
	for i, p := range people {
		if p == a {
			next := make([]address, 0, len(people)-1)
			next = append(next, people[:i]...)
			people = append(next, people[i+1:]...)
			return true
		}
	}
	return false
}

func mustGraph() *graph.Graph {
	gr, err := graph.NewChild(Scope, gen1.Reader(), graph.Options{HalfLife: HalfLife})
	if err != nil {
		panic(err.Error())
	}
	return gr
}

func caller(cur realm) address {
	// audit current_guard: safe, cur is the crossing function's own parameter,
	// which the runtime makes current on entry (gno AGENTS.md, interrealm).
	return cur.Previous().Address()
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func joined(a address) bool {
	for _, p := range people {
		if p == a {
			return true
		}
	}
	return false
}

func mustJoined(a address) {
	if !joined(a) {
		panic(a.String() + " has not joined the hackathon")
	}
}

// Join adds the caller to the participants.
func Join(cur realm) {
	a := caller(cur)
	if joined(a) {
		panic("already joined")
	}
	if len(people) >= MaxPeople {
		panic("the hackathon is full (" + strconv.Itoa(MaxPeople) + " people)")
	}
	people = append(people, a)
	chain.Emit("Joined", "addr", a.String())
}

// Leave removes the caller from the participants. What they declared stays
// in the graph, and stops counting for teams.
func Leave(cur realm) {
	a := caller(cur)
	mustJoined(a)
	remove(a)
	chain.Emit("Left", "addr", a.String())
}

// Set declares whom the caller would like to build with, -100..100, in the
// hackathon scope; both must have joined, except to remove an edge (weight
// 0), which works toward anybody. A negative weight keeps them out of the
// caller's team.
func Set(cur realm, to address, weight int) {
	a := caller(cur)
	if weight != 0 {
		mustJoined(a)
		mustJoined(to)
	}
	_, err := g.Set(Scope, a, to, weight, runtime.ChainHeight())
	must(err)
}

// Propose asks to pair the caller with to: matched pairs are seated together
// first, strongest first, as far as TeamSize allows (a person may hold up to
// graph.MatchSlots matches, more than a team). The graph's matching rules
// apply (mutual affinity, k slots).
func Propose(cur realm, to address) {
	a := caller(cur)
	mustJoined(a)
	mustJoined(to)
	_, err := g.Propose(Scope, a, to, runtime.ChainHeight())
	must(err)
}

// Unmatch dissolves the caller's pairing with other.
func Unmatch(cur realm, other address) {
	must(g.Unmatch(Scope, caller(cur), other))
}

// Refresh recomputes the caller's cluster in the hackathon scope.
func Refresh(cur realm) {
	_, err := g.Refresh(Scope, caller(cur), runtime.ChainHeight())
	must(err)
}

// People is the participants, in join order.
func People() []address { return append([]address{}, people...) }

// Reader is this realm's graph: generation 1 everywhere, its own hackathon
// scope.
func Reader() graph.View { return g.View() }

// Teams proposes teams of at most TeamSize from the participants, with the
// affinity chain's one builder (p/moul/affinity/teams, rule C): a match or a
// tie of mutual builder.Glue or more keeps two people together, a weaker tie
// only decides seating, a veto in the scope or globally keeps them apart.
func Teams() []builder.Team { return builder.Build(g.View(), Scope, people, TeamSize) }

// Render is the hackathon: participants, actions and the proposed teams.
func Render(path string) string {
	out := md.H1("Hackathon teams") +
		"Join, say whom you would like to build with, and the graph proposes teams of " +
		strconv.Itoa(TeamSize) + ": matched pairs and ties of " + strconv.Itoa(builder.Glue) + " or more (yours here, else your " +
		"global ones) stay together, weaker ties only decide seating, nobody sits with someone they keep away. " +
		"This realm reads generation 1 live and owns " +
		md.InlineCode(Scope) + ".\n\n" +
		ui.Action("Join", "Join") + " · " +
		ui.Action("I would build with", "Set", "to", "", "weight", "50") + " · " +
		ui.Action("Pair me for sure", "Propose", "to", "") + "\n\n"
	out += md.H2("Proposed teams") +
		strconv.Itoa(len(people)) + " of " + strconv.Itoa(MaxPeople) + " places taken.\n\n"
	proposed := Teams()
	if len(proposed) == 0 {
		return out + "Nobody has joined yet.\n"
	}
	t := ui.NewTable("team", "members", "cohesion", "matched pairs")
	for i, tm := range proposed {
		names := make([]string, 0, len(tm.Members))
		for _, a := range tm.Members {
			names = append(names, ui.Addr(a))
		}
		t.Row(strconv.Itoa(i+1), strings.Join(names, ", "), strconv.Itoa(tm.Cohesion), strconv.Itoa(tm.Matched))
	}
	return out + t.String()
}
