package iface

import (
	"testing"

	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// toy is an affinity.Reader written from scratch, with no graph package
// behind it: the builder must work on any implementation of the ABI.
type toy struct {
	w     map[string]int
	label map[address]address
}

func (t toy) Edge(_ string, a, b address) (abi.Edge, bool) {
	w, ok := t.w[a.String()+">"+b.String()]
	return abi.Edge{From: a, To: b, Weight: w}, ok
}
func (t toy) Out(string, address, int) []abi.Edge { return nil }
func (t toy) In(string, address, int) []abi.Edge  { return nil }
func (t toy) Mutual(s string, a, b address) int {
	ab, _ := t.Edge(s, a, b)
	ba, _ := t.Edge(s, b, a)
	return abi.MutualOf(ab.Weight, ba.Weight)
}
func (t toy) Suggest(string, address, int) []abi.Suggestion { return nil }
func (t toy) Cluster(_ string, a address) address {
	if l, ok := t.label[a]; ok {
		return l
	}
	return a
}
func (t toy) Matches(string, address) []abi.Match { return nil }

func (t toy) pair(a, b address, ab, ba int) {
	t.w[a.String()+">"+b.String()] = ab
	t.w[b.String()+">"+a.String()] = ba
}

func TestTeams(t *testing.T) {
	a, b, c, d := testutils.TestAddress("a"), testutils.TestAddress("b"), testutils.TestAddress("c"), testutils.TestAddress("d")
	r := toy{w: map[string]int{}, label: map[address]address{}}
	r.pair(a, b, 90, 90)
	r.pair(c, d, 80, 80)
	r.pair(a, c, -10, 50) // a keeps c away
	r.label[a], r.label[b] = a, a
	r.label[c], r.label[d] = c, c

	teams := Teams(r, "", []address{d, c, b, a, a}, 2)
	uassert.Equal(t, 2, len(teams))
	uassert.Equal(t, 90, teams[0].Cohesion+teams[1].Cohesion-80, "a with b, c with d")
	for _, team := range teams {
		uassert.Equal(t, 2, len(team.Members), "duplicates are ignored")
	}

	// Size 3: c must never join a's team, whatever the arithmetic says.
	for _, team := range Teams(r, "", []address{a, b, c, d}, 3) {
		hasA, hasC := false, false
		for _, m := range team.Members {
			hasA = hasA || m == a
			hasC = hasC || m == c
		}
		uassert.False(t, hasA && hasC, "a vetoed c")
	}
}

func ExampleRender() {
	print(Render(""))
	// Output:
	// # A team builder on the affinity ABI
	// This realm imports only the interface package. Give it any affinity.Reader and a group, and it forms teams that keep clusters together, maximise mutual affinity and never seat two people together when either keeps the other away.
	//
	// ```go
	// teams := iface.Teams(affinity.Reader(), "", people, 4)
	// md := iface.RenderTeams(affinity.Reader(), "", people, 4)
	// ```
}
