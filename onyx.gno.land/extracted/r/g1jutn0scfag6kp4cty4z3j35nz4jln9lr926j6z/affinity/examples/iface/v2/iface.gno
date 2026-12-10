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

// Teams splits people into teams of at most size, keeping clusters together,
// then maximising mutual affinity, and never seating two people together
// when either keeps the other away. Deterministic: same reader, same people,
// same teams.
func Teams(r abi.Reader, scope string, people []address, size int) []Team {
	if size < 1 {
		size = 1
	}
	if len(people) > MaxPeople {
		people = people[:MaxPeople]
	}
	order := make([]member, 0, len(people))
	seen := map[address]bool{}
	for _, p := range people {
		if seen[p] {
			continue
		}
		seen[p] = true
		order = append(order, member{addr: p, label: r.Cluster(scope, p)})
	}
	sort.Sort(byLabel(order))
	maxTeams := (len(order) + size - 1) / size

	var teams []Team
	for _, m := range order {
		best, bestScore := -1, 0
		for i, t := range teams {
			if len(t.Members) >= size || vetoedWith(r, scope, m.addr, t.Members) {
				continue
			}
			s := 0
			for _, o := range t.Members {
				s += r.Mutual(scope, m.addr, o)
			}
			if best < 0 || s > bestScore {
				best, bestScore = i, s
			}
		}
		if best < 0 || (bestScore == 0 && len(teams) < maxTeams) {
			teams = append(teams, Team{Members: []address{m.addr}})
			continue
		}
		teams[best].Members = append(teams[best].Members, m.addr)
		teams[best].Cohesion += bestScore
	}
	return teams
}

func vetoedWith(r abi.Reader, scope string, a address, members []address) bool {
	for _, o := range members {
		ab, _ := r.Edge(scope, a, o)
		ba, _ := r.Edge(scope, o, a)
		if abi.Vetoed(ab.Weight, ba.Weight) {
			return true
		}
	}
	return false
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
		"and a group, and it forms teams that keep clusters together, maximise mutual " +
		"affinity and never seat two people together when either keeps the other away.\n\n" +
		md.LanguageCodeBlock("go", `teams := iface.Teams(affinity.Reader(), "", people, 4)
md := iface.RenderTeams(affinity.Reader(), "", people, 4)`)
}

type member struct {
	addr  address
	label address
}

type byLabel []member

func (s byLabel) Len() int      { return len(s) }
func (s byLabel) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byLabel) Less(i, j int) bool {
	if s[i].label != s[j].label {
		return s[i].label < s[j].label
	}
	return s[i].addr < s[j].addr
}
