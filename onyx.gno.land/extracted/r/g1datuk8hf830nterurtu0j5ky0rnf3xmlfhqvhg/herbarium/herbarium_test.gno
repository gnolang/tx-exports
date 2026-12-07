package herbarium

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1datuk8hf830nterurtu0j5ky0rnf3xmlfhqvhg/genetics"
)

const (
	alice = "g1alice000000000000000000000000000000000"
	bob   = "g1bob00000000000000000000000000000000000"
)

func reset() {
	specimens = nil
}

func expectPanic(t *testing.T, what string, f func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("expected panic: %s", what)
		}
	}()
	f()
}

func TestGerminateFlow(t *testing.T) {
	reset()
	sp := germinate(alice, "Rose", 100)
	if sp.ID != 0 || sp.Generation != 0 || sp.MotherID != -1 || sp.FatherID != -1 {
		t.Fatalf("bad founder: %+v", sp)
	}
	if sp.Owner != alice {
		t.Fatalf("owner = %q, want alice", sp.Owner)
	}
	if sp.Name != "Rose" || sp.Latin == "" || sp.Born != 100 {
		t.Fatalf("bad founder fields: %+v", sp)
	}
	if !sp.Open {
		t.Fatal("founders should start open for pollination")
	}
	if SpecimenCount() != 1 {
		t.Fatalf("count = %d, want 1", SpecimenCount())
	}
	// Germination is deterministic for identical inputs.
	reset()
	again := germinate(alice, "Rose", 100)
	if again.Genotype != sp.Genotype || again.Latin != sp.Latin {
		t.Fatal("germination is not deterministic")
	}
	// Empty names get an automatic label.
	noname := germinate(alice, "   ", 101)
	if noname.Name != "Specimen #1" {
		t.Fatalf("auto name = %q, want %q", noname.Name, "Specimen #1")
	}
}

func TestCrossFlow(t *testing.T) {
	reset()
	m := germinate(alice, "Mother", 100)
	f := germinate(alice, "Father", 100)
	child := crossSpecimens(alice, m.ID, f.ID, "Child", 101)
	if child.Generation != 1 {
		t.Fatalf("child generation = %d, want 1", child.Generation)
	}
	if child.MotherID != m.ID || child.FatherID != f.ID {
		t.Fatalf("child lineage wrong: mother %d father %d", child.MotherID, child.FatherID)
	}
	if child.Owner != alice {
		t.Fatalf("child owner = %q, want alice", child.Owner)
	}
	if m.Children != 1 || f.Children != 1 {
		t.Fatalf("parent children counters = %d/%d, want 1/1", m.Children, f.Children)
	}
	// Every child allele must be inherited from a parent at that locus.
	for locus := 0; locus < genetics.NumLoci; locus++ {
		pool := map[byte]bool{
			m.Genotype.Pairs[locus][0]: true, m.Genotype.Pairs[locus][1]: true,
			f.Genotype.Pairs[locus][0]: true, f.Genotype.Pairs[locus][1]: true,
		}
		for _, al := range child.Genotype.Pairs[locus] {
			if !pool[al] {
				t.Fatalf("locus %d: child allele %q not in either parent", locus, al)
			}
		}
	}
	kids := childrenOf(m.ID)
	if len(kids) != 1 || kids[0] != child.ID {
		t.Fatalf("childrenOf(mother) = %v, want [%d]", kids, child.ID)
	}
}

func TestCrossPermissions(t *testing.T) {
	reset()
	m := germinate(alice, "AliceMother", 100)
	f := germinate(bob, "BobFather", 100)
	own := germinate(alice, "AliceFather", 100)

	// Bob cannot cross with Alice's mother.
	expectPanic(t, "non-owner crossing someone else's mother", func() {
		crossSpecimens(bob, m.ID, f.ID, "Nope", 101)
	})
	// Self-cross is refused.
	expectPanic(t, "self cross", func() {
		crossSpecimens(alice, m.ID, m.ID, "Nope", 101)
	})
	// Bob's father starts open (founder), so Alice may use him.
	child := crossSpecimens(alice, m.ID, f.ID, "HalfBob", 101)
	if child == nil || child.ID != 3 {
		t.Fatalf("cross with open foreign father failed: %+v", child)
	}
	// Once Bob closes his specimen, Alice can no longer use it...
	setPollination(bob, f.ID, false)
	expectPanic(t, "closed foreign father", func() {
		crossSpecimens(alice, m.ID, f.ID, "Nope", 102)
	})
	// ...but Bob still can (he keeps it), and Alice can use her own anytime.
	if c := crossSpecimens(alice, m.ID, own.ID, "AllAlice", 102); c == nil {
		t.Fatal("cross with own closed father should work")
	}
	// Pollination flags are owner-only.
	expectPanic(t, "non-owner setting pollination", func() {
		setPollination(alice, f.ID, true)
	})
	// Unknown specimens are refused.
	expectPanic(t, "unknown specimen", func() {
		crossSpecimens(alice, m.ID, 999, "Nope", 103)
	})
}

func TestLineageThreeGenerations(t *testing.T) {
	reset()
	a := germinate(alice, "Adam", 100)
	b := germinate(alice, "Eve", 100)
	gen1 := crossSpecimens(alice, a.ID, b.ID, "GenOne", 101)
	c := germinate(alice, "Cain", 100)
	gen2 := crossSpecimens(alice, gen1.ID, c.ID, "GenTwo", 102)
	if gen2.Generation != 2 {
		t.Fatalf("grandchild generation = %d, want 2", gen2.Generation)
	}
	// The family tree page shows all three generations.
	tree := Render("tree/" + strconv.Itoa(gen2.ID))
	for _, want := range []string{"GenTwo", "GenOne", "Adam", "Eve", "Cain", "Ancestors", "Descendants"} {
		if !strings.Contains(tree, want) {
			t.Fatalf("tree page missing %q:\n%s", want, tree)
		}
	}
	// The founder's tree shows descendants down to generation 2.
	ftree := Render("tree/" + strconv.Itoa(a.ID))
	if !strings.Contains(ftree, "GenTwo") {
		t.Fatalf("founder tree missing grandchild:\n%s", ftree)
	}
	// The specimen card shows genotype, parents and offspring.
	card := Render("specimen/" + strconv.Itoa(gen1.ID))
	for _, want := range []string{"GenOne", gen1.Genotype.String(), "Adam", "Eve", "GenTwo"} {
		if !strings.Contains(card, want) {
			t.Fatalf("specimen card missing %q:\n%s", want, card)
		}
	}
}

func TestRenderPages(t *testing.T) {
	reset()
	home := Render("")
	if !strings.Contains(home, "Mendel's Herbarium") || !strings.Contains(home, "Specimens:** 0") {
		t.Fatalf("empty home page wrong:\n%s", home)
	}
	germinate(alice, "Solo", 100)
	home = Render("")
	if !strings.Contains(home, "Solo") {
		t.Fatalf("home gallery missing specimen:\n%s", home)
	}
	learn := Render("learn")
	for _, want := range []string{"Punnett", "9:3:3:1", "3:1", "test cross"} {
		if !strings.Contains(learn, want) {
			t.Fatalf("learn page missing %q", want)
		}
	}
	if got := Render("specimen/99"); !strings.Contains(got, "404") {
		t.Fatalf("unknown specimen should 404, got:\n%s", got)
	}
	if got := Render("nonsense"); !strings.Contains(got, "404") {
		t.Fatalf("unknown page should 404, got:\n%s", got)
	}
}

// TestCrossingWrappers exercises the real crossing entry points end to end.
func TestCrossingWrappers(cur realm, t *testing.T) {
	reset()
	out := Germinate(cross(cur), "Wrapper Rose")
	if !strings.Contains(out, "Germinated #0") {
		t.Fatalf("Germinate returned %q", out)
	}
	out = Germinate(cross(cur), "Wrapper Tulip")
	if !strings.Contains(out, "Germinated #1") {
		t.Fatalf("Germinate returned %q", out)
	}
	if specimens[0].Owner == "" || specimens[0].Owner != specimens[1].Owner {
		t.Fatalf("wrapper caller not recorded consistently: %q vs %q", specimens[0].Owner, specimens[1].Owner)
	}
	out = Cross(cross(cur), 0, 1, "Wrapper Child")
	if !strings.Contains(out, "generation 1") {
		t.Fatalf("Cross returned %q", out)
	}
	out = SetPollination(cross(cur), 0, false)
	if !strings.Contains(out, "closed") {
		t.Fatalf("SetPollination returned %q", out)
	}
}

