// Package iface is a team builder that depends on the affinity ABI and on
// nothing else: not on the graph package, not on any realm. It takes any
// affinity.Reader and forms teams from clusters and mutual ties.
//
// Hand it the first generation's Reader, the second generation's (a
// rich.Reader, which it also accepts and uses for interests when present),
// a scoped ecosystem's, or an implementation written by somebody else: it
// cannot tell, and does not need to. That is what an interface-only package
// buys.
//
// It holds no state. The team functions are plain reads a realm or a
// maketx run script calls with whichever Reader it has. Besides the ABI it
// imports the optional rich ABI, interfaces only, to show interests.
package iface

import (
	"sort"
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/rich/v1"
	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
)

// MaxPeople bounds one call: the builder compares everybody with everybody
// already placed, so the work is quadratic in the group.
const MaxPeople = 32

// Team is one formed group.
type Team struct {
	Members []address
	// Cohesion is the sum of mutual affinity over every pair in the team.
	Cohesion int
}

// Teams splits people into teams of at most size, never seating two people
// together when either keeps the other away. Deterministic: same reader,
// same people, same teams.
//
//  1. Groups grow pair by pair, strongest mutual affinity first: a pair joins
//     its two groups when they fit in size together and nobody in one keeps
//     anybody in the other away. So a pair is split only by a veto, or when
//     one of the two is tied at least as strongly to somebody in their own
//     team (seating cluster by cluster split the strongest pair for a weak
//     bridge on onyx-1, PR 432).
//  2. Groups are seated largest first, into the team with room they have
//     the most affinity with, a shared cluster breaking a tie, else a team of
//     their own while fewer exist than len(people)/size rounded up. A group
//     is never broken up to fill a team, so that count is a target, not a
//     bound.
//
// Bounded: at most MaxPeople people, three reads per pair.
func Teams(r abi.Reader, scope string, people []address, size int) []Team {
	if size < 1 {
		size = 1
	}
	var who []address
	seen := map[address]bool{}
	for _, p := range people {
		if !seen[p] && len(who) < MaxPeople {
			seen[p] = true
			who = append(who, p)
		}
	}
	mu := map[string]int{}
	veto := map[string]bool{}
	var ties []tie
	for i, a := range who {
		for _, b := range who[i+1:] {
			ab, _ := r.Edge(scope, a, b)
			ba, _ := r.Edge(scope, b, a)
			if abi.Vetoed(ab.Weight, ba.Weight) {
				veto[key(a, b)] = true
			} else if m := r.Mutual(scope, a, b); m > 0 {
				mu[key(a, b)] = m
				ties = append(ties, tie{a, b, m})
			}
		}
	}
	sort.Sort(byTie(ties))
	vetoed := func(xs, ys []address) bool {
		for _, x := range xs {
			for _, y := range ys {
				if veto[key(x, y)] {
					return true
				}
			}
		}
		return false
	}
	sum := func(xs, ys []address) int {
		s := 0
		for _, x := range xs {
			for _, y := range ys {
				s += mu[key(x, y)]
			}
		}
		return s
	}

	group := map[address]int{}
	groups := make([][]address, len(who))
	for i, a := range who {
		group[a], groups[i] = i, []address{a}
	}
	for _, t := range ties {
		ga, gb := group[t.a], group[t.b]
		if ga == gb || len(groups[ga])+len(groups[gb]) > size || vetoed(groups[ga], groups[gb]) {
			continue
		}
		for _, x := range groups[gb] {
			group[x] = ga
		}
		groups[ga] = append(groups[ga], groups[gb]...)
		groups[gb] = nil
	}

	var order []member
	for _, gr := range groups {
		if len(gr) > 0 {
			order = append(order, member{addrs: gr, label: r.Cluster(scope, gr[0])})
		}
	}
	sort.Sort(bySize(order))
	maxTeams := (len(who) + size - 1) / size
	var teams []Team
	var labels []address
	for _, m := range order {
		best, bestScore, bestShared := -1, -1, false
		for i, t := range teams {
			if len(t.Members)+len(m.addrs) > size || vetoed(t.Members, m.addrs) {
				continue
			}
			s, shared := sum(t.Members, m.addrs), labels[i] == m.label
			if s > bestScore || (s == bestScore && shared && !bestShared) {
				best, bestScore, bestShared = i, s, shared
			}
		}
		if best < 0 || (bestScore == 0 && !bestShared && len(teams) < maxTeams) {
			teams = append(teams, Team{Members: append([]address{}, m.addrs...)})
			labels = append(labels, m.label)
			continue
		}
		teams[best].Members = append(teams[best].Members, m.addrs...)
	}
	for i := range teams {
		ms := teams[i].Members
		for j, a := range ms {
			teams[i].Cohesion += sum([]address{a}, ms[j+1:])
		}
	}
	return teams
}

func key(a, b address) string {
	if a < b {
		return a.String() + "|" + b.String()
	}
	return b.String() + "|" + a.String()
}

// RenderTeams is Teams as markdown, with interests when r is a
// rich.Reader.
func RenderTeams(r abi.Reader, scope string, people []address, size int) string {
	rr, isRich := r.(rich.Reader)
	t := ui.NewTable("team", "members", "cohesion")
	for i, team := range Teams(r, scope, people, size) {
		names := make([]string, 0, len(team.Members))
		for _, m := range team.Members {
			name := ui.Addr(m)
			if isRich {
				if p, ok := rr.Profile(m); ok && len(p.Interests) > 0 {
					name += " (" + ui.Cell(strings.Join(p.Interests, ", ")) + ")"
				}
			}
			names = append(names, name)
		}
		t.Row(strconv.Itoa(i+1), strings.Join(names, ", "), strconv.Itoa(team.Cohesion))
	}
	return t.OrEmpty("Nobody to place.")
}

// Render explains the builder: it has no Reader of its own to show.
func Render(path string) string {
	if path != "" {
		return md.H1("Not found") + "No such view: " + ui.Inline(path) + "\n"
	}
	return md.H1("A team builder on the affinity ABI") +
		"This realm imports only the interface package. Give it any affinity.Reader " +
		"and a group, and it forms teams around the strongest mutual ties first, so a strong pair " +
		"is never split for a weak bridge, and never seats two people together when either keeps " +
		"the other away.\n\n" +
		md.LanguageCodeBlock("go", `teams := iface.Teams(affinity.Reader(), "", people, 4)
md := iface.RenderTeams(affinity.Reader(), "", people, 4)`)
}

// member is one group to seat, under its first member's cluster label.
type member struct {
	addrs []address
	label address
}

// bySize seats larger groups first, then by label and first member.
type bySize []member

func (s bySize) Len() int      { return len(s) }
func (s bySize) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s bySize) Less(i, j int) bool {
	if len(s[i].addrs) != len(s[j].addrs) {
		return len(s[i].addrs) > len(s[j].addrs)
	}
	if s[i].label != s[j].label {
		return s[i].label < s[j].label
	}
	return s[i].addrs[0] < s[j].addrs[0]
}

// tie is a mutual pair, a before b in the people list.
type tie struct {
	a, b  address
	score int
}

// byTie is strongest first, then by the pair's addresses.
type byTie []tie

func (s byTie) Len() int      { return len(s) }
func (s byTie) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byTie) Less(i, j int) bool {
	if s[i].score != s[j].score {
		return s[i].score > s[j].score
	}
	ki, kj := key(s[i].a, s[i].b), key(s[j].a, s[j].b)
	return ki < kj
}
