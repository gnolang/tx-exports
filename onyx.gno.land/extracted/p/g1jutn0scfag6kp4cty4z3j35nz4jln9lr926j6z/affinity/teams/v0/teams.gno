// Package teams proposes teams from any affinity.Reader: who likes whom
// becomes groups of at most k people, and two people who keep each other away
// never share one.
//
// It is the one team builder of the affinity chain, a pure library on the
// ABI (gno.land/p/moul/affinity/v0) and nothing else, so any realm and any
// implementation of the ABI can use it. r/moul/affinity/examples/teams runs
// it over its own "hackathon:" scope, r/moul/affinity/examples/iface over
// whatever Reader it is handed.
//
// Rule C: only a match, or a tie of mutual affinity Glue or more, glues two
// people into the same team; a weaker tie only decides where somebody sits
// among the places left. So a pair at Glue or more is never split, except by a
// veto or by a match or a tie at least as strong inside one of the two's own
// team, and weak ties only group people as far as the teams still pack: two
// weak triangles and a weak pair make two teams of 4 for k = 4, two strong
// triangles and a pair make 3 + 3 + 2, because breaking a strong group up is
// what the rule refuses.
package teams

import (
	"sort"

	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
)

const (
	// Glue is the mutual affinity from which a tie keeps two people
	// together; below it a tie only decides seating.
	Glue = 50
	// MaxPeople bounds one Build: it reads each person once and compares
	// groups pairwise, so its work grows with the square.
	MaxPeople = 32
)

// Team is one proposed team.
type Team struct {
	Members []address
	// Cohesion is the sum of affinity over every pair in the team: the
	// pair's mutual in the scope, else its global mutual.
	Cohesion int
	// Matched is how many of its pairs are matches in the scope.
	Matched int
}

// Build proposes teams of at most k from people, reading r in scope.
// Duplicates are ignored and only the first MaxPeople people count.
//
// A pair's affinity is its mutual in scope, or its global mutual when it has
// none in scope: a scope starts from who already likes whom, and what the
// pair declared in it overrides that, lower or higher. A negative edge either
// way, in scope or globally, is a veto: the two never share a team.
//
//  1. Groups grow pair by pair: matched pairs first (any score: a match is
//     both people asking to sit together), strongest first, then every tie
//     of Glue or more, strongest first. A pair joins its two groups when they
//     fit in k together and nobody in one keeps anybody in the other away.
//  2. Weaker ties then grow groups the same way, strongest first, but only
//     while the groups still pack into the target number of teams:
//     len(people)/k rounded up, or what the strong groups already need when
//     that is more. So weak ties decide who sits with whom among the places
//     left, not how many teams there are.
//  3. Groups are seated largest first, into the team with room they have the
//     most affinity with, a shared cluster label breaking a tie; else into a
//     team of their own while fewer teams than the target exist. When vetoes
//     or the order leave more teams than the target, seating without opening
//     teams early, then from the step-1 groups alone, is tried as well, and
//     the fewest teams win. A group is never broken up, so the target is not
//     a bound.
//
// The never-split promise needs k >= 2 (k = 1 seats everybody alone), and a
// Reader whose Out lists every edge of a person (graph's does, up to MaxOut):
// vetoes are read from Out, where they sort last.
//
// Deterministic (no map order reaches the result) and bounded: each person is
// read once (an Out and a Mutuals scan per scope, their cluster and their
// matches), then the work is in memory.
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
				if !in[m.Addr] || m.Addr == a || m.Score <= 0 {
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
	strength := map[address]int{} // a person's summed affinity to the others
	for i := range ties {
		ties[i].score = f.mu[key(ties[i].a, ties[i].b)]
		strength[ties[i].a] += ties[i].score
		strength[ties[i].b] += ties[i].score
	}
	var glue, weak []pair
	for _, t := range ties {
		if t.score >= Glue {
			glue = append(glue, t)
		} else {
			// Among equal weak ties, the pair more tied to the rest first:
			// a weak triangle closes before a weak pair takes its places.
			t.rank = strength[t.a] + strength[t.b]
			weak = append(weak, t)
		}
	}
	sort.Sort(byPairScore(glue))
	sort.Sort(byPairScore(weak))

	// 1. Matched pairs, strongest first, then by pair; then every strong tie.
	var matches []pair
	for _, a := range who {
		for _, m := range r.Matches(scope, a, 0) {
			if in[m.Addr] && a < m.Addr {
				matches = append(matches, pair{a: a, b: m.Addr, score: m.Score})
			}
		}
	}
	sort.Sort(byPairScore(matches))
	group := map[address]int{} // person -> group index
	var groups [][]address
	for _, a := range who {
		group[a] = len(groups)
		groups = append(groups, []address{a})
	}
	merge := func(p pair, target int) {
		ga, gb := group[p.a], group[p.b]
		if ga == gb || len(groups[ga])+len(groups[gb]) > k || f.vetoed(groups[ga], groups[gb]) {
			return
		}
		if target > 0 && binsAfter(groups, ga, gb, k) > target {
			return
		}
		for _, x := range groups[gb] {
			group[x] = ga
		}
		groups[ga] = append(groups[ga], groups[gb]...)
		groups[gb] = nil
	}
	for _, list := range [][]pair{matches, glue} {
		for _, p := range list {
			merge(p, 0)
		}
	}
	strong := copyGroups(groups)
	// 2. Weak ties grow groups too, strongest first, but only while the
	// groups still pack into the target number of teams: they decide who
	// sits with whom among the places the strong groups leave.
	target := (len(who) + k - 1) / k
	if b := binsAfter(groups, -1, -1, k); b > target {
		target = b
	}
	for _, p := range weak {
		merge(p, target)
	}

	// 3. Seat the groups. The first seating spreads groups with no tie to any
	// team over new teams up to the target; when vetoes or an unlucky order
	// leave it with more teams than the target, seating without spreading,
	// then from the strong groups alone, may need fewer, and the fewest wins.
	label := map[address]address{}
	for _, a := range who {
		label[a] = r.Cluster(scope, a)
	}
	teams := seatGroups(groups, label, f, k, target, true)
	if len(teams) > target {
		for _, alt := range []struct {
			gs     [][]address
			spread bool
		}{{groups, false}, {strong, true}, {strong, false}} {
			if t := seatGroups(alt.gs, label, f, k, target, alt.spread); len(t) < len(teams) {
				teams = t
			}
		}
	}

	out := make([]Team, 0, len(teams))
	for _, t := range teams {
		tm := Team{Members: t.members}
		for i, a := range t.members {
			for _, b := range t.members[i+1:] {
				tm.Cohesion += f.mu[key(a, b)]
			}
		}
		for _, p := range matches {
			if contains(t.members, p.a) && contains(t.members, p.b) {
				tm.Matched++
			}
		}
		out = append(out, tm)
	}
	return out
}

// seatGroups seats groups largest first, each under its members' most
// common cluster label, into the team with room they have the most affinity
// with, a shared label breaking a tie. With spread, a group with no affinity
// to any team opens a new one while fewer than target exist; without, a new
// team opens only when no team has room. A veto rules a team out either way.
func seatGroups(groups [][]address, label map[address]address, f facts, k, target int, spread bool) []seat {
	var seats []seat
	for _, gr := range groups {
		if len(gr) > 0 {
			seats = append(seats, seat{members: gr, label: commonLabel(label, gr)})
		}
	}
	// The most constrained first, among groups of a size: a group that keeps
	// more people away has fewer teams it may join (DSatur's rule).
	for i := range seats {
		for _, other := range groups {
			if len(other) > 0 && other[0] != seats[i].members[0] && f.vetoed(seats[i].members, other) {
				seats[i].vetoes++
			}
		}
	}
	sort.Sort(bySeat(seats))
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
		if best < 0 || (spread && bestScore == 0 && !bestShared && len(teams) < target) {
			teams = append(teams, seat{members: append([]address{}, s.members...), label: s.label})
			continue
		}
		teams[best].members = append(teams[best].members, s.members...)
	}
	return teams
}

// copyGroups copies the group lists, so later merges leave the copy alone.
func copyGroups(groups [][]address) [][]address {
	out := make([][]address, len(groups))
	for i, gr := range groups {
		out[i] = append([]address{}, gr...)
	}
	return out
}

// binsAfter is how many teams of k first-fit decreasing packs the groups
// into, groups ga and gb counted as one (pass -1, -1 for none). Vetoes are
// not counted: it is the bound weak ties must keep, not the seating itself.
func binsAfter(groups [][]address, ga, gb, k int) int {
	var sizes []int
	for i, gr := range groups {
		if len(gr) == 0 || i == gb {
			continue
		}
		n := len(gr)
		if i == ga && gb >= 0 {
			n += len(groups[gb])
		}
		// Insert in decreasing order: at most MaxPeople sizes.
		j := len(sizes)
		sizes = append(sizes, n)
		for j > 0 && sizes[j-1] < n {
			sizes[j] = sizes[j-1]
			j--
		}
		sizes[j] = n
	}
	var room []int
	for _, n := range sizes {
		placed := false
		for i := range room {
			if room[i] >= n {
				room[i] -= n
				placed = true
				break
			}
		}
		if !placed {
			room = append(room, k-n)
		}
	}
	return len(room)
}

// TeamOf is the index of the team a sits in, or -1.
func TeamOf(ts []Team, a address) int {
	for i, t := range ts {
		if contains(t.Members, a) {
			return i
		}
	}
	return -1
}

type pair struct {
	a, b  address
	score int
	rank  int // orders equal scores, higher first
}

// ordered is the pair a, b with the smaller address first.
func ordered(a, b address) pair {
	if b < a {
		a, b = b, a
	}
	return pair{a: a, b: b}
}

// byPairScore is strongest first, then higher rank, then by the pair's
// addresses.
type byPairScore []pair

func (s byPairScore) Len() int      { return len(s) }
func (s byPairScore) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byPairScore) Less(i, j int) bool {
	if s[i].score != s[j].score {
		return s[i].score > s[j].score
	}
	if s[i].rank != s[j].rank {
		return s[i].rank > s[j].rank
	}
	if s[i].a != s[j].a {
		return s[i].a < s[j].a
	}
	return s[i].b < s[j].b
}

type seat struct {
	members []address
	label   address
	vetoes  int // how many other groups this one keeps away, or is kept away by
}

// bySeat seats larger groups first, then the most constrained, a label's
// groups together.
type bySeat []seat

func (s bySeat) Len() int      { return len(s) }
func (s bySeat) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s bySeat) Less(i, j int) bool {
	if len(s[i].members) != len(s[j].members) {
		return len(s[i].members) > len(s[j].members)
	}
	if s[i].vetoes != s[j].vetoes {
		return s[i].vetoes > s[j].vetoes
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
func commonLabel(label map[address]address, gr []address) address {
	count := map[address]int{}
	var best address
	for _, a := range gr {
		l := label[a]
		count[l]++
		if best == "" || count[l] > count[best] || (count[l] == count[best] && l < best) {
			best = l
		}
	}
	return best
}

// facts is what Build read about the participants, by unordered pair: who
// keeps whom away (either way, in scope or globally) and the pair's affinity
// (its mutual in scope, else its global mutual).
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
