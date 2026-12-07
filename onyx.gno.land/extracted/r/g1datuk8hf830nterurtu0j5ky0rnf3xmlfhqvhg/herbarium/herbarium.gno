// Mendel's Herbarium is a living herbarium on-chain: plant specimens are
// bred, not minted. Every specimen carries real genes (four loci with
// dominant/recessive expression, computed by the pure genetics package), and
// crossing two specimens produces offspring whose genotype is drawn by an
// actual Punnett-square inheritance engine. The realm keeps the collection,
// the lineage, and renders specimen cards and family trees in gnoweb.
package herbarium

import (
	"chain/runtime"
	"crypto/sha256"
	"strconv"
	"strings"

	"gno.land/p/g1datuk8hf830nterurtu0j5ky0rnf3xmlfhqvhg/genetics"
)

// RealmPath is this realm's own path, used to build gnoweb links.
const RealmPath = "/r/g1datuk8hf830nterurtu0j5ky0rnf3xmlfhqvhg/herbarium"

const (
	maxSpecimens = 500 // garden capacity; keeps state growth bounded
	maxNameLen   = 32
)

// Specimen is one plant in the herbarium.
type Specimen struct {
	ID         int
	Name       string // keeper-given name
	Latin      string // procedural Latin binomial, from the genetics package
	Owner      string // keeper address (bech32)
	Genotype   genetics.Genotype
	MotherID   int // -1 for founders germinated from seed
	FatherID   int // -1 for founders
	Generation int // founders are generation 0
	Open       bool // open as a pollen (father) parent for other keepers
	Born       int64 // block height at which the specimen appeared
	Children   int // number of times this specimen has been a parent
}

var specimens []*Specimen

// --- internal helpers (caller passed explicitly so flows are testable) ---

func seedFor(parts ...string) uint64 {
	h := sha256.Sum256([]byte(strings.Join(parts, "|")))
	var s uint64
	for i := 0; i < 8; i++ {
		s = s<<8 | uint64(h[i])
	}
	return s
}

func cleanName(name string, id int) string {
	name = strings.TrimSpace(name)
	if len(name) > maxNameLen {
		name = name[:maxNameLen]
	}
	if name == "" {
		name = "Specimen #" + strconv.Itoa(id)
	}
	return name
}

func mustSpecimen(id int) *Specimen {
	if id < 0 || id >= len(specimens) {
		panic("herbarium: specimen #" + strconv.Itoa(id) + " does not exist")
	}
	return specimens[id]
}

func germinate(caller, name string, height int64) *Specimen {
	if len(specimens) >= maxSpecimens {
		panic("herbarium: the garden is full")
	}
	id := len(specimens)
	seed := seedFor("germinate", caller, strconv.Itoa(id), strconv.FormatInt(height, 10))
	g := genetics.GenotypeFromSeed(seed)
	sp := &Specimen{
		ID:         id,
		Name:       cleanName(name, id),
		Latin:      genetics.LatinName(g, seed),
		Owner:      caller,
		Genotype:   g,
		MotherID:   -1,
		FatherID:   -1,
		Generation: 0,
		Open:       true, // founders start open so the garden is social from day one
		Born:       height,
	}
	specimens = append(specimens, sp)
	return sp
}

func crossSpecimens(caller string, motherID, fatherID int, name string, height int64) *Specimen {
	if len(specimens) >= maxSpecimens {
		panic("herbarium: the garden is full")
	}
	m := mustSpecimen(motherID)
	f := mustSpecimen(fatherID)
	if motherID == fatherID {
		panic("herbarium: a specimen cannot cross with itself")
	}
	if m.Owner != caller {
		panic("herbarium: you do not keep the mother specimen")
	}
	if f.Owner != caller && !f.Open {
		panic("herbarium: the pollen parent is not open for pollination")
	}
	seed := seedFor("cross", m.Genotype.Compact(), f.Genotype.Compact(),
		strconv.Itoa(len(specimens)), strconv.FormatInt(height, 10))
	childGenotype := genetics.Cross(m.Genotype, f.Genotype, genetics.NewRNG(seed))
	gen := m.Generation
	if f.Generation > gen {
		gen = f.Generation
	}
	id := len(specimens)
	child := &Specimen{
		ID:         id,
		Name:       cleanName(name, id),
		Latin:      genetics.LatinName(childGenotype, seed),
		Owner:      caller,
		Genotype:   childGenotype,
		MotherID:   motherID,
		FatherID:   fatherID,
		Generation: gen + 1,
		Open:       false,
		Born:       height,
	}
	specimens = append(specimens, child)
	m.Children++
	f.Children++
	return child
}

func setPollination(caller string, id int, open bool) *Specimen {
	sp := mustSpecimen(id)
	if sp.Owner != caller {
		panic("herbarium: you do not keep this specimen")
	}
	sp.Open = open
	return sp
}

// childrenOf returns the IDs of a specimen's direct offspring, in order.
func childrenOf(id int) []int {
	var out []int
	for _, sp := range specimens {
		if sp.MotherID == id || sp.FatherID == id {
			out = append(out, sp.ID)
		}
	}
	return out
}

// --- crossing functions (the public, on-chain API) ---

// Germinate creates a new founder specimen from seed. Its genotype is
// derived deterministically from the caller's address, the specimen count,
// and the block height. Returns a summary of the new specimen.
func Germinate(cur realm, name string) string {
	caller := cur.Previous().Address().String()
	sp := germinate(caller, name, runtime.ChainHeight())
	return "Germinated #" + strconv.Itoa(sp.ID) + " " + sp.Name + " (" + sp.Latin + ") - " +
		genetics.Express(sp.Genotype).Summary() + " - genotype " + sp.Genotype.String()
}

// Cross breeds two specimens: the mother (which the caller must keep) and
// the pollen parent (which must be open for pollination, or kept by the
// caller). The offspring's genotype is computed by the Punnett inheritance
// engine in the genetics package. Returns a summary of the offspring.
func Cross(cur realm, motherID, fatherID int, name string) string {
	caller := cur.Previous().Address().String()
	child := crossSpecimens(caller, motherID, fatherID, name, runtime.ChainHeight())
	m := specimens[motherID]
	f := specimens[fatherID]
	return "Crossed #" + strconv.Itoa(motherID) + " " + m.Name + " x #" + strconv.Itoa(fatherID) + " " + f.Name +
		" -> #" + strconv.Itoa(child.ID) + " " + child.Name + " (" + child.Latin + "), generation " +
		strconv.Itoa(child.Generation) + " - " + genetics.Express(child.Genotype).Summary() +
		" - genotype " + child.Genotype.String()
}

// SetPollination marks one of the caller's specimens open or closed as a
// pollen parent for other keepers.
func SetPollination(cur realm, id int, open bool) string {
	caller := cur.Previous().Address().String()
	sp := setPollination(caller, id, open)
	if open {
		return "#" + strconv.Itoa(sp.ID) + " " + sp.Name + " is now open for pollination"
	}
	return "#" + strconv.Itoa(sp.ID) + " " + sp.Name + " is now closed for pollination"
}

// SpecimenCount returns how many specimens the herbarium holds.
func SpecimenCount() int {
	return len(specimens)
}
