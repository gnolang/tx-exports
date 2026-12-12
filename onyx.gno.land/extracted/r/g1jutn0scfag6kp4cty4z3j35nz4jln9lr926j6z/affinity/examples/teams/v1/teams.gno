// Package teams is a hackathon team builder on the affinity graph: one realm
// that imports the canonical graph, runs its own copy over the "hackathon:"
// scope, and turns who-likes-whom into proposed teams.
//
// Participants Join, declare in the hackathon scope whom they would like to
// build with (Set), and may lock a pairing in with Propose, the graph's
// incremental matching. Teams() then proposes groups of at most TeamSize:
// matched pairs sit together first, then the strongest ties, a pair's
// affinity being its mutual in the hackathon scope or else its global one, and
// two people never share a team when either keeps the other away, in the
// hackathon scope or in the global graph it reads through.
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
	"sort"
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v2"
	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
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
	// compares people pairwise, so its reads grow with the square.
	MaxPeople = 32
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

// Team is one proposed team.
type Team struct {
	Members []address
	// Cohesion is the sum of affinity over every pair in the team: the
	// pair's mutual in the scope, else its global mutual.
	Cohesion int
	// Matched is how many of its pairs are matches.
	Matched int
}

// Teams proposes teams of at most TeamSize from the participants.
func Teams() []Team { return Build(g.View(), Scope, people, TeamSize) }

// Build proposes teams of at most k from people, reading r in scope. It
// takes any affinity.Reader, so another realm can run it over its own graph.
//
// A pair's affinity is its mutual in scope, or its global mutual when it has
// none in scope: a hackathon starts from who already likes whom, and what
// the pair declared for the hackathon overrides it.
//
//  1. Groups grow pair by pair: matched pairs first, strongest first, then
//     every other pair with affinity, strongest first. A pair joins its two
//     groups when they fit in k together and nobody in one keeps anybody in
//     the other away.
//  2. Groups are seated largest first: into the team with room they have the
//     most affinity with, a shared cluster label breaking a tie, else a team
//     of their own while fewer teams exist than len(people)/k rounded up. A
//     veto, either way, rules a team out.
//
// So a pair ends up split only when one of the two keeps the other away, or
// one of them is matched, or tied at least as strongly, to somebody in their
// own team (the live onyx-1 run seated a weak bridge before the strongest
// pair, which seating by cluster first allowed; TestBuildKeepsStrongPairs).
// The price: a group is never broken up to fill a team, so len(people)/k
// rounded up is a target, not a bound. Two triangles and a pair make three
// teams of 3, 3 and 2 for k = 4, however weak their ties.
//
// Deterministic, and bounded: at most MaxPeople people, each read once (two
// Out scans, two Mutuals scans, their cluster and matches), then pure work.
func Build(r abi.Reader, scope string, people []address, k int) []Team {
	if k < 1 {
		k = 1
	}
	in := map[address]bool{}
	var who []address
	for _, p := range people {
		if !in[p] && len(who) < MaxPeople {
			in[p] = true
			who = append(who, p)
		}
	}
	scopes := []string{scope}
	if scope != abi.Global {
		scopes = append(scopes, abi.Global)
	}
	f := facts{veto: map[string]bool{}, mu: map[string]int{}}
	scoped := map[string]bool{} // the pair has a mutual in scope, which wins
	var ties []pair
	for _, a := range who {
		for _, s := range scopes {
			for _, e := range r.Out(s, a, 0) {
				if e.Weight < 0 && in[e.To] {
					f.veto[key(a, e.To)] = true
				}
			}
		}
		for _, s := range scopes {
			for _, m := range r.Mutuals(s, a, 0) {
				if !in[m.Addr] || m.Score <= 0 {
					continue
				}
				kk := key(a, m.Addr)
				if _, seen := f.mu[kk]; !seen {
					ties = append(ties, ordered(a, m.Addr))
				}
				if s == scope {
					f.mu[kk], scoped[kk] = m.Score, true
				} else if !scoped[kk] {
					f.mu[kk] = m.Score
				}
			}
		}
	}
	for i := range ties {
		ties[i].score = f.mu[key(ties[i].a, ties[i].b)]
	}
	sort.Sort(byPairScore(ties))

	// 1. Matched pairs, strongest first, then by pair; then every tie.
	var pairs []pair
	for _, a := range who {
		for _, m := range r.Matches(scope, a, 0) {
			if in[m.Addr] && a < m.Addr {
				pairs = append(pairs, pair{a, m.Addr, m.Score})
			}
		}
	}
	sort.Sort(byPairScore(pairs))
	group := map[address]int{} // person -> group index
	var groups [][]address
	for _, a := range who {
		group[a] = len(groups)
		groups = append(groups, []address{a})
	}
	for _, list := range [][]pair{pairs, ties} {
		for _, p := range list {
			ga, gb := group[p.a], group[p.b]
			if ga == gb || len(groups[ga])+len(groups[gb]) > k || f.vetoed(groups[ga], groups[gb]) {
				continue
			}
			for _, x := range groups[gb] {
				group[x] = ga
			}
			groups[ga] = append(groups[ga], groups[gb]...)
			groups[gb] = nil
		}
	}

	// 2. Seat the groups, each under its members' most common cluster label.
	var seats []seat
	for _, gr := range groups {
		if len(gr) == 0 {
			continue
		}
		seats = append(seats, seat{members: gr, label: commonLabel(r, scope, gr)})
	}
	sort.Sort(bySeat(seats))
	maxTeams := (len(who) + k - 1) / k
	var teams []seat
	for _, s := range seats {
		best, bestScore, bestShared := -1, -1, false
		for i, t := range teams {
			if len(t.members)+len(s.members) > k || f.vetoed(t.members, s.members) {
				continue
			}
			score, shared := f.sum(t.members, s.members), t.label == s.label
			if score > bestScore || (score == bestScore && shared && !bestShared) {
				best, bestScore, bestShared = i, score, shared
			}
		}
		if best < 0 || (bestScore == 0 && !bestShared && len(teams) < maxTeams) {
			teams = append(teams, seat{members: append([]address{}, s.members...), label: s.label})
			continue
		}
		teams[best].members = append(teams[best].members, s.members...)
	}

	out := make([]Team, 0, len(teams))
	for _, t := range teams {
		tm := Team{Members: t.members}
		for i, a := range t.members {
			for _, b := range t.members[i+1:] {
				tm.Cohesion += f.mu[key(a, b)]
			}
		}
		for _, p := range pairs {
			if contains(t.members, p.a) && contains(t.members, p.b) {
				tm.Matched++
			}
		}
		out = append(out, tm)
	}
	return out
}

type pair struct {
	a, b  address
	score int
}

// ordered is the pair a, b with the smaller address first.
func ordered(a, b address) pair {
	if b < a {
		a, b = b, a
	}
	return pair{a: a, b: b}
}

type byPairScore []pair

func (s byPairScore) Len() int      { return len(s) }
func (s byPairScore) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byPairScore) Less(i, j int) bool {
	if s[i].score != s[j].score {
		return s[i].score > s[j].score
	}
	if s[i].a != s[j].a {
		return s[i].a < s[j].a
	}
	return s[i].b < s[j].b
}

type seat struct {
	members []address
	label   address
}

// bySeat seats larger groups first, a label's groups together.
type bySeat []seat

func (s bySeat) Len() int      { return len(s) }
func (s bySeat) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s bySeat) Less(i, j int) bool {
	if len(s[i].members) != len(s[j].members) {
		return len(s[i].members) > len(s[j].members)
	}
	if s[i].label != s[j].label {
		return s[i].label < s[j].label
	}
	return s[i].members[0] < s[j].members[0]
}

func contains(list []address, a address) bool {
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}

// commonLabel is the cluster most of the group's members carry, ties to the
// smallest label.
func commonLabel(r abi.Reader, scope string, gr []address) address {
	count := map[address]int{}
	var best address
	for _, a := range gr {
		l := r.Cluster(scope, a)
		count[l]++
		if best == "" || count[l] > count[best] || (count[l] == count[best] && l < best) {
			best = l
		}
	}
	return best
}

// facts is what Build read about the participants, by unordered pair: who
// keeps whom away (either way, in scope or globally) and the pair's
// affinity (its mutual in scope, else its global mutual).
type facts struct {
	veto map[string]bool
	mu   map[string]int
}

func key(a, b address) string {
	if a < b {
		return a.String() + "|" + b.String()
	}
	return b.String() + "|" + a.String()
}

func (f facts) sum(xs, ys []address) int {
	s := 0
	for _, x := range xs {
		for _, y := range ys {
			s += f.mu[key(x, y)]
		}
	}
	return s
}

func (f facts) vetoed(xs, ys []address) bool {
	for _, x := range xs {
		for _, y := range ys {
			if f.veto[key(x, y)] {
				return true
			}
		}
	}
	return false
}

// Render is the hackathon: participants, actions and the proposed teams.
func Render(path string) string {
	out := md.H1("Hackathon teams") +
		"Join, say whom you would like to build with, and the graph proposes teams of " +
		strconv.Itoa(TeamSize) + ": matched pairs together, then the strongest ties (yours here, else your " +
		"global ones), nobody with someone they keep away. This realm reads generation 1 live and owns " +
		md.InlineCode(Scope) + ".\n\n" +
		ui.Action("Join", "Join") + " · " +
		ui.Action("I would build with", "Set", "to", "", "weight", "50") + " · " +
		ui.Action("Pair me for sure", "Propose", "to", "") + "\n\n"
	out += md.H2("Proposed teams") +
		strconv.Itoa(len(people)) + " of " + strconv.Itoa(MaxPeople) + " places taken.\n\n"
	teams := Teams()
	if len(teams) == 0 {
		return out + "Nobody has joined yet.\n"
	}
	t := ui.NewTable("team", "members", "cohesion", "matched pairs")
	for i, tm := range teams {
		names := make([]string, 0, len(tm.Members))
		for _, a := range tm.Members {
			names = append(names, ui.Addr(a))
		}
		t.Row(strconv.Itoa(i+1), strings.Join(names, ", "), strconv.Itoa(tm.Cohesion), strconv.Itoa(tm.Matched))
	}
	return out + t.String()
}
