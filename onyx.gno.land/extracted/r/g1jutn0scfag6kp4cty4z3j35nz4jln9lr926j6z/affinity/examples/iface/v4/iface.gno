// Package iface is a team builder that depends on the affinity ABI and on
// pure libraries over it, never on the graph package or a realm. It takes any
// affinity.Reader and forms teams with p/moul/affinity/teams.
//
// Hand it the first generation's Reader, the second generation's (a
// rich.Reader, which it also accepts and uses for interests when present),
// a scoped ecosystem's, or an implementation written by somebody else: it
// cannot tell, and does not need to. That is what an interface-only package
// buys.
//
// It holds no state. The team functions are plain reads a realm or a
// maketx run script calls with whichever Reader it has. Besides the ABI it
// imports the optional rich ABI, interfaces only, to show interests, and the
// team builder, which reads nothing but the ABI either.
package iface

import (
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/rich/v1"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/teams/v0"
	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
)

// MaxPeople bounds one call, the builder's own bound.
const MaxPeople = teams.MaxPeople

// Teams splits people into teams of at most size with the affinity chain's
// one builder, p/moul/affinity/teams, itself a library on the ABI alone:
// matched pairs and ties of mutual teams.Glue or more stay together, weaker
// ties only decide seating, and two people never share a team when either
// keeps the other away. Deterministic: same reader, same people, same teams.
func Teams(r abi.Reader, scope string, people []address, size int) []teams.Team {
	return teams.Build(r, scope, people, size)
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
		"This realm imports only the interface package and the team builder over it. Give it any " +
		"affinity.Reader and a group: matches and ties of mutual " + strconv.Itoa(teams.Glue) + " or more " +
		"stay together, weaker ties only decide seating, so a strong pair is never split for a weak " +
		"bridge, and nobody sits with someone they keep away.\n\n" +
		md.LanguageCodeBlock("go", `teams := iface.Teams(affinity.Reader(), "", people, 4)
md := iface.RenderTeams(affinity.Reader(), "", people, 4)`)
}
