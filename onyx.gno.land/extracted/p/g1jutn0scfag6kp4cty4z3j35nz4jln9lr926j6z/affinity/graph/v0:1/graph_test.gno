package graph

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v0"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v0"
	"gno.land/p/nt/testutils/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
	erin  = testutils.TestAddress("erin")
	frank = testutils.TestAddress("frank")
)

func person(i int) address { return testutils.TestAddress("p" + strconv.Itoa(i)) }

func newRoot(t *testing.T) *Graph {
	t.Helper()
	g, err := NewGraph("", nil, lineage.Root)
	if err != nil {
		t.Fatal(err.Error())
	}
	return g
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err.Error())
	}
}

// both sets a mutual pair in one line.
func both(t *testing.T, g *Graph, scope string, a, b address, ab, ba int) {
	t.Helper()
	must(t, g.Set(scope, a, b, ab, 1))
	must(t, g.Set(scope, b, a, ba, 1))
}

func TestSetValidation(t *testing.T) {
	g, _ := NewGraph("example:", nil, lineage.Root)
	cases := []struct {
		name   string
		scope  string
		from   address
		to     address
		weight int
		ok     bool
	}{
		{"own scope", "example:", alice, bob, 50, true},
		{"sub scope", "example:x", alice, bob, 50, true},
		{"outside the prefix", "", alice, bob, 50, false},
		{"bad charset", "example:X", alice, bob, 50, false},
		{"weight too high", "example:", alice, bob, 101, false},
		{"weight too low", "example:", alice, bob, -101, false},
		{"self edge", "example:", alice, alice, 50, false},
		{"invalid address", "example:", alice, address("nope"), 50, false},
	}
	for _, c := range cases {
		err := g.Set(c.scope, c.from, c.to, c.weight, 1)
		if (err == nil) != c.ok {
			t.Errorf("%s: err = %v, want ok=%v", c.name, err, c.ok)
		}
	}
}

func TestMutualAndVeto(t *testing.T) {
	g := newRoot(t)
	must(t, g.Set("", alice, bob, 80, 10))
	if g.Mutual("", alice, bob) != 0 {
		t.Errorf("a one-sided edge is worth nothing")
	}
	must(t, g.Set("", bob, alice, 30, 11))
	if got := g.Mutual("", alice, bob); got != 30 {
		t.Errorf("Mutual = %d, want min(80,30)=30", got)
	}
	if m := g.Mutuals("", alice); len(m) != 1 || m[0].Addr != bob || m[0].Score != 30 {
		t.Errorf("the mutual index must follow the edges, got %v", m)
	}
	must(t, g.Set("", bob, alice, -5, 12))
	if g.Mutual("", alice, bob) != 0 || len(g.Mutuals("", alice)) != 0 {
		t.Errorf("a negative weight vetoes the pair")
	}
	must(t, g.Set("", bob, alice, 0, 13))
	if _, ok := g.Edge("", bob, alice); ok {
		t.Errorf("weight 0 removes the edge")
	}
	if e, _ := g.Edge("", alice, bob); e.Weight != 80 || e.Height != 10 || e.Scope != "" {
		t.Errorf("Edge = %v", e)
	}
}

func TestOutAndIn(t *testing.T) {
	g := newRoot(t)
	must(t, g.Set("", alice, bob, 10, 1))
	must(t, g.Set("", alice, carol, 90, 1))
	must(t, g.Set("", alice, dave, -20, 1))
	must(t, g.Set("", alice, erin, 90, 1))
	var got []string
	for _, e := range g.Out("", alice, 0) {
		got = append(got, strconv.Itoa(e.Weight))
	}
	if strings.Join(got, ",") != "90,90,10,-20" {
		t.Errorf("Out order = %v", got)
	}
	if out := g.Out("", alice, 2); len(out) != 2 {
		t.Errorf("Out limit, got %d", len(out))
	}
	must(t, g.Set("", bob, carol, 5, 1))
	if in := g.In("", carol, 0); len(in) != 2 {
		t.Errorf("In(carol) = %v", in)
	}
}

func TestOutDegreeCap(t *testing.T) {
	g := newRoot(t)
	for i := 0; i < MaxOut; i++ {
		must(t, g.Set("", alice, person(i), 1, 1))
	}
	if g.Set("", alice, person(MaxOut), 1, 1) == nil {
		t.Errorf("edge %d must be refused", MaxOut+1)
	}
	if err := g.Set("", alice, person(0), 50, 2); err != nil {
		t.Errorf("updating an existing edge at the cap must work: %s", err.Error())
	}
}

func TestSuggest(t *testing.T) {
	g := newRoot(t)
	both(t, g, "", alice, bob, 80, 80)
	both(t, g, "", bob, carol, 50, 50)
	both(t, g, "", bob, dave, 90, 90)
	both(t, g, "", bob, erin, 70, 70)
	both(t, g, "", alice, frank, 100, 100)
	both(t, g, "", frank, carol, 60, 60)
	must(t, g.Set("", alice, dave, 10, 1))  // alice already knows dave
	must(t, g.Set("", erin, alice, -10, 1)) // erin keeps alice away

	got := g.Suggest("", alice, 10)
	// carol: via bob 80*50/100=40, via frank 100*60/100=60 -> 100, two paths
	if len(got) != 1 || got[0].Addr != carol || got[0].Score != 100 || got[0].Via != 2 {
		t.Fatalf("Suggest = %v", got)
	}
	if len(g.Suggest("", alice, 0)) != 0 {
		t.Errorf("n=0 suggests nothing")
	}
	// A one-sided crush never surfaces anybody.
	must(t, g.Set("", carol, alice, 0, 1))
	g2 := newRoot(t)
	must(t, g2.Set("", alice, bob, 100, 1))
	must(t, g2.Set("", bob, carol, 100, 1))
	must(t, g2.Set("", carol, bob, 100, 1))
	if len(g2.Suggest("", alice, 5)) != 0 {
		t.Errorf("without reciprocity there is no discovery")
	}
}

func TestClusters(t *testing.T) {
	g := newRoot(t)
	if g.Cluster("", alice) != alice {
		t.Errorf("a newcomer is their own cluster")
	}
	// Two triangles, linked by nothing.
	both(t, g, "", alice, bob, 90, 90)
	both(t, g, "", bob, carol, 90, 90)
	both(t, g, "", carol, alice, 90, 90)
	both(t, g, "", dave, erin, 90, 90)
	both(t, g, "", erin, frank, 90, 90)
	both(t, g, "", frank, dave, 90, 90)
	for _, a := range []address{alice, bob, carol, dave, erin, frank} {
		must(t, g.Refresh("", a))
	}
	l1, l2 := g.Cluster("", alice), g.Cluster("", dave)
	if g.Cluster("", bob) != l1 || g.Cluster("", carol) != l1 {
		t.Errorf("one triangle, one label: %s %s %s", l1, g.Cluster("", bob), g.Cluster("", carol))
	}
	if g.Cluster("", erin) != l2 || g.Cluster("", frank) != l2 {
		t.Errorf("the other triangle, one label: %s %s %s", l2, g.Cluster("", erin), g.Cluster("", frank))
	}
	if l1 == l2 {
		t.Errorf("unconnected groups must not share a label")
	}
	// Vetoing every tie makes you your own cluster again.
	must(t, g.Set("", alice, bob, -1, 2))
	must(t, g.Set("", alice, carol, -1, 2))
	if g.Cluster("", alice) != alice {
		t.Errorf("no mutual tie, no cluster: got %s", g.Cluster("", alice))
	}
}

func TestMatching(t *testing.T) {
	g := newRoot(t)
	if _, err := g.Propose("", alice, bob, 1); err == nil {
		t.Errorf("no mutual affinity, no proposal")
	}
	both(t, g, "", alice, bob, 60, 60)
	if _, err := g.Propose("", alice, bob, 1); err != nil {
		t.Fatal(err.Error())
	}
	if _, err := g.Propose("", bob, alice, 1); err == nil {
		t.Errorf("a pair matches once")
	}
	if m := g.Matches("", bob); len(m) != 1 || m[0].Addr != alice || m[0].Score != 60 {
		t.Errorf("Matches(bob) = %v", m)
	}

	// Fill bob's slots with weaker matches (bob already has alice at 60).
	for i := 0; i < MatchSlots-1; i++ {
		both(t, g, "", bob, person(i), 10+i, 10+i)
		if _, err := g.Propose("", person(i), bob, 1); err != nil {
			t.Fatalf("filling slot %d: %s", i, err.Error())
		}
	}
	if len(g.Matches("", bob)) != MatchSlots {
		t.Fatalf("bob should be full")
	}
	// A weaker proposal is refused and changes nothing.
	both(t, g, "", bob, carol, 5, 5)
	if _, err := g.Propose("", carol, bob, 1); err == nil {
		t.Errorf("a proposal weaker than every match must be refused")
	}
	// A stronger one bumps the weakest (person 0 at 10).
	both(t, g, "", bob, dave, 99, 99)
	out, err := g.Propose("", dave, bob, 1)
	if err != nil {
		t.Fatal(err.Error())
	}
	if len(out.Bumped) != 1 || out.Bumped[0] != person(0) {
		t.Errorf("Bumped = %v, want person 0", out.Bumped)
	}
	if len(g.Matches("", person(0))) != 0 {
		t.Errorf("the bumped side is unlinked too")
	}
	if m := g.Matches("", bob); m[0].Addr != dave || len(m) != MatchSlots {
		t.Errorf("strongest first, still k slots: %v", m)
	}

	// A veto dissolves the match at both ends.
	must(t, g.Set("", alice, bob, -50, 2))
	if indexOf(g.Matches("", bob), alice) >= 0 || len(g.Matches("", alice)) != 0 {
		t.Errorf("a vetoed pair must be unmatched")
	}
	// A rescore keeps the match and updates both ends.
	must(t, g.Set("", dave, bob, 70, 3))
	if m := g.Matches("", dave); len(m) != 1 || m[0].Score != 70 {
		t.Errorf("rescored match = %v", m)
	}
	// Unmatch, from either side.
	must(t, g.Unmatch("", bob, dave))
	if len(g.Matches("", dave)) != 0 {
		t.Errorf("Unmatch must reach both ends")
	}
	if g.Unmatch("", bob, dave) == nil {
		t.Errorf("unmatching a non-match must fail")
	}
}

func TestBumpCap(t *testing.T) {
	g := newRoot(t)
	// victim is matched to MaxBumps+1 hubs, each full of weak matches; a
	// stronger newcomer at every hub displaces the victim each time.
	victim := testutils.TestAddress("victim")
	bumps := 0
	for h := 0; h <= MaxBumps; h++ {
		hub := testutils.TestAddress("hub" + strconv.Itoa(h))
		both(t, g, "", hub, victim, 1, 1)
		if _, err := g.Propose("", victim, hub, 100); err != nil {
			t.Fatal(err.Error())
		}
		for i := 0; i < MatchSlots-1; i++ {
			p := testutils.TestAddress("h" + strconv.Itoa(h) + "p" + strconv.Itoa(i))
			both(t, g, "", hub, p, 50, 50)
			if _, err := g.Propose("", p, hub, 100); err != nil {
				t.Fatal(err.Error())
			}
		}
		strong := testutils.TestAddress("h" + strconv.Itoa(h) + "strong")
		both(t, g, "", hub, strong, 90, 90)
		_, err := g.Propose("", strong, hub, 100)
		if h < MaxBumps {
			if err != nil {
				t.Fatalf("bump %d: %s", h, err.Error())
			}
			bumps++
		} else if err == nil || !strings.Contains(err.Error(), "protected until block") {
			t.Errorf("bump %d must hit the cap, got %v", h, err)
		}
	}
	if bumps != MaxBumps {
		t.Errorf("bumps = %d", bumps)
	}
	// The window rolls over.
	hub := testutils.TestAddress("hub" + strconv.Itoa(MaxBumps))
	strong := testutils.TestAddress("h" + strconv.Itoa(MaxBumps) + "strong")
	if _, err := g.Propose("", strong, hub, 100+BumpWindow); err != nil {
		t.Errorf("after the window the bump goes through: %s", err.Error())
	}
}

func TestChildGraph(t *testing.T) {
	parent := newRoot(t)
	both(t, parent, "", alice, bob, 80, 80)

	child, err := NewGraph("example:", parent.View(), lineage.Follow)
	if err != nil {
		t.Fatal(err.Error())
	}
	if child.Mutual("", alice, bob) != 80 {
		t.Errorf("the child inherits the parent's edges at once")
	}
	if child.Set("", alice, carol, 50, 1) == nil {
		t.Errorf("the child cannot write the parent's scope")
	}
	both(t, child, "example:", alice, carol, 70, 70)
	if parent.Mutual("example:", alice, carol) != 0 {
		t.Errorf("a child's write never reaches the parent")
	}
	// Follow: the parent's later write is visible in the child.
	both(t, parent, "", bob, carol, 40, 40)
	if child.Mutual("", bob, carol) != 40 {
		t.Errorf("follow must see the parent's later write")
	}
	if got := child.Suggest("", alice, 5); len(got) != 1 || got[0].Addr != carol {
		t.Errorf("suggestions in the inherited scope = %v", got)
	}

	// A foreign Reader cannot be a parent.
	if _, err := NewGraph("x:", foreign{}, lineage.Follow); err == nil {
		t.Errorf("a parent without rows must be refused")
	}
}

func TestSnapshotView(t *testing.T) {
	g := newRoot(t)
	both(t, g, "", alice, bob, 80, 80)
	id, err := g.Snapshot()
	must(t, err)
	snap, err := g.SnapshotView(id)
	must(t, err)
	pin := g.Pin()
	must(t, g.Set("", alice, bob, -1, 2))
	if snap.Mutual("", alice, bob) != 80 || pin.Mutual("", alice, bob) != 80 {
		t.Errorf("a snapshot keeps the old graph")
	}
	if g.View().Mutual("", alice, bob) != 0 {
		t.Errorf("the live view moves on")
	}
}

// foreign is an affinity.Reader with no rows behind it.
type foreign struct{}

func (foreign) Edge(string, address, address) (affinity.Edge, bool)  { return affinity.Edge{}, false }
func (foreign) Out(string, address, int) []affinity.Edge             { return nil }
func (foreign) In(string, address, int) []affinity.Edge              { return nil }
func (foreign) Mutual(string, address, address) int                  { return 0 }
func (foreign) Suggest(string, address, int) []affinity.Suggestion   { return nil }
func (foreign) Cluster(_ string, a address) address                  { return a }
func (foreign) Matches(string, address) []affinity.Match             { return nil }

// View must satisfy the ABI, checked at compile time.
var _ affinity.Reader = View{}
