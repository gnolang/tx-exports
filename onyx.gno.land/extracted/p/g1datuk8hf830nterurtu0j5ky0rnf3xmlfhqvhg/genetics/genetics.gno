// Package genetics is a pure Mendelian inheritance engine.
//
// It models a small, fixed gene set for herbarium specimens: four loci with
// complete dominant/recessive expression. It provides Punnett-square crosses,
// exact expected phenotype ratios (by full enumeration, integer arithmetic
// only), deterministic pseudo-random offspring selection, procedural Latin
// names, and ASCII plant portraits. Everything here is deterministic and
// chain-safe: no floats, no external entropy, no I/O.
package genetics

import (
	"strconv"
	"strings"
)

// Locus indices, in display order.
const (
	LocusColour = iota // flower colour: P (purple) dominant over p (white)
	LocusHeight        // height:        T (tall)   dominant over t (short)
	LocusLeaf          // leaf shape:    R (round)  dominant over r (pointed)
	LocusBloom         // bloom season:  E (spring) dominant over e (autumn)
	NumLoci
)

// Locus describes one gene: a pair of alleles with dominant/recessive
// expression.
type Locus struct {
	Trait     string // human name of the trait, e.g. "Flower colour"
	Dominant  byte   // dominant allele symbol, e.g. 'P'
	Recessive byte   // recessive allele symbol, e.g. 'p'
	DomTrait  string // phenotype when at least one dominant allele is present
	RecTrait  string // phenotype when homozygous recessive
}

// Loci is the fixed gene set carried by every specimen.
var Loci = [NumLoci]Locus{
	{Trait: "Flower colour", Dominant: 'P', Recessive: 'p', DomTrait: "Purple", RecTrait: "White"},
	{Trait: "Height", Dominant: 'T', Recessive: 't', DomTrait: "Tall", RecTrait: "Short"},
	{Trait: "Leaf shape", Dominant: 'R', Recessive: 'r', DomTrait: "Round leaves", RecTrait: "Pointed leaves"},
	{Trait: "Bloom season", Dominant: 'E', Recessive: 'e', DomTrait: "Spring bloom", RecTrait: "Autumn bloom"},
}

// Genotype is the full genetic makeup of a specimen: one allele pair per
// locus. Each pair is normalised so the dominant allele, when present, is
// stored first (e.g. "Pp", never "pP").
type Genotype struct {
	Pairs [NumLoci][2]byte
}

// normalizePair orders a pair of alleles dominant-first.
func normalizePair(locus int, a, b byte) [2]byte {
	dom := Loci[locus].Dominant
	if a == dom || b != dom {
		return [2]byte{a, b}
	}
	return [2]byte{b, a}
}

// ParseGenotype parses a compact 8-letter genotype such as "PpTtRrEe"
// (two alleles per locus, in Loci order). It panics on malformed input.
func ParseGenotype(s string) Genotype {
	if len(s) != 2*NumLoci {
		panic("genetics: genotype must have exactly " + strconv.Itoa(2*NumLoci) + " alleles")
	}
	var g Genotype
	for i := 0; i < NumLoci; i++ {
		a, b := s[2*i], s[2*i+1]
		loc := Loci[i]
		for _, al := range []byte{a, b} {
			if al != loc.Dominant && al != loc.Recessive {
				panic("genetics: allele " + string(al) + " is not valid at locus " + loc.Trait)
			}
		}
		g.Pairs[i] = normalizePair(i, a, b)
	}
	return g
}

// String renders the genotype space-separated, e.g. "Pp Tt Rr Ee".
func (g Genotype) String() string {
	parts := make([]string, NumLoci)
	for i := 0; i < NumLoci; i++ {
		parts[i] = string(g.Pairs[i][0]) + string(g.Pairs[i][1])
	}
	return strings.Join(parts, " ")
}

// Compact renders the genotype without spaces, e.g. "PpTtRrEe".
func (g Genotype) Compact() string {
	var sb strings.Builder
	for i := 0; i < NumLoci; i++ {
		sb.WriteByte(g.Pairs[i][0])
		sb.WriteByte(g.Pairs[i][1])
	}
	return sb.String()
}

// LocusPair returns the normalised two-letter genotype at one locus, e.g. "Pp".
func (g Genotype) LocusPair(locus int) string {
	return string(g.Pairs[locus][0]) + string(g.Pairs[locus][1])
}

// IsHomozygous reports whether the pair at a locus carries two identical
// alleles.
func (g Genotype) IsHomozygous(locus int) bool {
	return g.Pairs[locus][0] == g.Pairs[locus][1]
}

// IsCarrier reports whether the specimen carries a hidden recessive allele
// at a locus (heterozygous: it shows the dominant trait but can pass the
// recessive one to offspring).
func (g Genotype) IsCarrier(locus int) bool {
	return !g.IsHomozygous(locus) && g.Pairs[locus][0] == Loci[locus].Dominant
}

// Phenotype is the expressed, visible form of a genotype: one trait string
// per locus.
type Phenotype struct {
	Traits [NumLoci]string
}

// Express resolves a genotype to its phenotype via dominant/recessive
// expression at every locus.
func Express(g Genotype) Phenotype {
	var ph Phenotype
	for i := 0; i < NumLoci; i++ {
		if g.Pairs[i][0] == Loci[i].Dominant || g.Pairs[i][1] == Loci[i].Dominant {
			ph.Traits[i] = Loci[i].DomTrait
		} else {
			ph.Traits[i] = Loci[i].RecTrait
		}
	}
	return ph
}

// Key is a stable identifier for a phenotype, e.g. "Purple|Tall|Round leaves|Spring bloom".
func (p Phenotype) Key() string {
	return strings.Join(p.Traits[:], "|")
}

// Summary is the human-readable phenotype, e.g. "Purple, Tall, Round leaves, Spring bloom".
func (p Phenotype) Summary() string {
	return strings.Join(p.Traits[:], ", ")
}

// RNG is a deterministic SplitMix64 pseudo-random generator. It exists so
// that offspring selection is reproducible from a seed derived on-chain
// (parents + block height) without floats or external entropy.
type RNG struct {
	state uint64
}

// NewRNG returns an RNG seeded with seed.
func NewRNG(seed uint64) *RNG {
	return &RNG{state: seed}
}

// Next returns the next 64-bit value in the sequence.
func (r *RNG) Next() uint64 {
	r.state += 0x9E3779B97F4A7C15
	z := r.state
	z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ^ (z >> 27)) * 0x94D049BB133111EB
	return z ^ (z >> 31)
}

// Intn returns a deterministic value in [0, n). It panics if n <= 0.
func (r *RNG) Intn(n int) int {
	if n <= 0 {
		panic("genetics: Intn with non-positive bound")
	}
	return int(r.Next() % uint64(n))
}

// SeedFromString derives a 64-bit seed from arbitrary text using FNV-1a.
func SeedFromString(s string) uint64 {
	var h uint64 = 0xcbf29ce484222325
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= 0x100000001b3
	}
	return h
}

// GenotypeFromSeed draws a founder genotype from a seed: at each locus each
// allele slot is dominant or recessive with equal probability.
func GenotypeFromSeed(seed uint64) Genotype {
	rng := NewRNG(seed)
	var g Genotype
	for i := 0; i < NumLoci; i++ {
		var pair [2]byte
		for j := 0; j < 2; j++ {
			if rng.Intn(2) == 0 {
				pair[j] = Loci[i].Dominant
			} else {
				pair[j] = Loci[i].Recessive
			}
		}
		g.Pairs[i] = normalizePair(i, pair[0], pair[1])
	}
	return g
}

// CrossLocus performs one-locus inheritance: the child receives one allele
// drawn uniformly from each parent's pair at that locus.
func CrossLocus(a, b Genotype, locus int, rng *RNG) [2]byte {
	x := a.Pairs[locus][rng.Intn(2)]
	y := b.Pairs[locus][rng.Intn(2)]
	return normalizePair(locus, x, y)
}

// Cross breeds two genotypes: at every locus the offspring inherits one
// allele from each parent, drawn with rng (Mendelian segregation, with
// independent assortment across loci).
func Cross(a, b Genotype, rng *RNG) Genotype {
	var child Genotype
	for i := 0; i < NumLoci; i++ {
		child.Pairs[i] = CrossLocus(a, b, i, rng)
	}
	return child
}

// PunnettCells returns the four equally likely offspring allele pairs at one
// locus, in Punnett-square order: (a0,b0), (a0,b1), (a1,b0), (a1,b1) where
// a0/a1 are parent A's gametes and b0/b1 parent B's.
func PunnettCells(a, b Genotype, locus int) [4][2]byte {
	var cells [4][2]byte
	k := 0
	for i := 0; i < 2; i++ {
		for j := 0; j < 2; j++ {
			cells[k] = normalizePair(locus, a.Pairs[locus][i], b.Pairs[locus][j])
			k++
		}
	}
	return cells
}

// PunnettSquare renders an ASCII Punnett square for one locus, e.g.:
//
//	     P       p
//	  +-------+-------+
//	P |  PP   |  Pp   |
//	  +-------+-------+
//	p |  Pp   |  pp   |
//	  +-------+-------+
func PunnettSquare(a, b Genotype, locus int) string {
	cells := PunnettCells(a, b, locus)
	cell := func(p [2]byte) string { return "  " + string(p[0]) + string(p[1]) + "   " }
	var sb strings.Builder
	sb.WriteString("     " + string(b.Pairs[locus][0]) + "       " + string(b.Pairs[locus][1]) + "\n")
	sb.WriteString("  +-------+-------+\n")
	sb.WriteString(string(a.Pairs[locus][0]) + " |" + cell(cells[0]) + "|" + cell(cells[1]) + "|\n")
	sb.WriteString("  +-------+-------+\n")
	sb.WriteString(string(a.Pairs[locus][1]) + " |" + cell(cells[2]) + "|" + cell(cells[3]) + "|\n")
	sb.WriteString("  +-------+-------+")
	return sb.String()
}

// PhenotypeCount pairs a phenotype key with the number of equally likely
// offspring (out of 256) expressing it.
type PhenotypeCount struct {
	Key   string
	Count int
}

// ExpectedPhenotypeCounts computes the exact expected phenotype distribution
// of a cross by enumerating all 4^NumLoci = 256 equally likely gamete
// combinations (integer arithmetic only). Counts always sum to 256.
func ExpectedPhenotypeCounts(a, b Genotype) map[string]int {
	counts := map[string]int{}
	total := 1
	for i := 0; i < NumLoci; i++ {
		total *= 4
	}
	for n := 0; n < total; n++ {
		var child Genotype
		m := n
		for locus := 0; locus < NumLoci; locus++ {
			cellIdx := m % 4
			m /= 4
			child.Pairs[locus] = PunnettCells(a, b, locus)[cellIdx]
		}
		counts[Express(child).Key()]++
	}
	return counts
}

// SortedCounts flattens a counts map into a slice sorted by count
// descending, then by key ascending (deterministic output for rendering).
func SortedCounts(counts map[string]int) []PhenotypeCount {
	out := make([]PhenotypeCount, 0, len(counts))
	for k, v := range counts {
		out = append(out, PhenotypeCount{Key: k, Count: v})
	}
	// Insertion sort: small slices, deterministic.
	for i := 1; i < len(out); i++ {
		for j := i; j > 0; j-- {
			if out[j].Count > out[j-1].Count ||
				(out[j].Count == out[j-1].Count && out[j].Key < out[j-1].Key) {
				out[j], out[j-1] = out[j-1], out[j]
			} else {
				break
			}
		}
	}
	return out
}

// GCD returns the greatest common divisor of two non-negative integers.
func GCD(a, b int) int {
	for b != 0 {
		a, b = b, a%b
	}
	return a
}

// RatioString reduces a two-way count to its classic Mendelian ratio form,
// e.g. RatioString(192, 64) == "3:1".
func RatioString(x, y int) string {
	if x == 0 && y == 0 {
		return "0:0"
	}
	g := GCD(x, y)
	if g == 0 {
		g = 1
	}
	return strconv.Itoa(x/g) + ":" + strconv.Itoa(y/g)
}

// LocusPhenotypeCounts returns how many of the 4 Punnett cells at a locus
// express the dominant vs the recessive phenotype, e.g. (3, 1) for Aa x Aa.
func LocusPhenotypeCounts(a, b Genotype, locus int) (dominant, recessive int) {
	for _, cell := range PunnettCells(a, b, locus) {
		if cell[0] == Loci[locus].Dominant || cell[1] == Loci[locus].Dominant {
			dominant++
		} else {
			recessive++
		}
	}
	return dominant, recessive
}

var genera = []string{
	"Mendelia", "Punnettia", "Allelia", "Herbaria", "Genetia",
	"Dominia", "Recessia", "Hybridia", "Segregia", "Diploidia",
}

var epithetsPurple = []string{"purpurea", "violacea", "regia", "imperialis", "amethystina"}
var epithetsWhite = []string{"alba", "nivea", "candida", "pallida", "lactea"}

// LatinName generates a deterministic procedural Latin-ish binomial for a
// genotype: the genus is drawn from the seed, the epithet from the flower
// colour phenotype (purple vs white).
func LatinName(g Genotype, seed uint64) string {
	rng := NewRNG(seed ^ 0x5DEECE66D)
	genus := genera[rng.Intn(len(genera))]
	ph := Express(g)
	var epithet string
	if ph.Traits[LocusColour] == Loci[LocusColour].DomTrait {
		epithet = epithetsPurple[rng.Intn(len(epithetsPurple))]
	} else {
		epithet = epithetsWhite[rng.Intn(len(epithetsWhite))]
	}
	return genus + " " + epithet
}

// ASCIIPlant draws a text portrait of a specimen from its phenotype:
// flower colour and bloom season shape the flower, height sets the stem
// length, leaf shape sets the leaves.
func ASCIIPlant(g Genotype) string {
	ph := Express(g)
	petal := "@"
	if ph.Traits[LocusColour] == Loci[LocusColour].RecTrait {
		petal = "o"
	}
	var lines []string
	if ph.Traits[LocusBloom] == Loci[LocusBloom].DomTrait {
		// Spring: open flower.
		lines = append(lines,
			"     .-\"-.",
			"    ("+petal+"   "+petal+")",
			"     '-"+petal+"-'",
			"       |",
		)
	} else {
		// Autumn: a closed bud.
		lines = append(lines,
			"      ("+petal+")",
			"     ("+petal+petal+petal+")",
			"       |",
		)
	}
	leafL, leafR := "()", "()"
	if ph.Traits[LocusLeaf] == Loci[LocusLeaf].RecTrait {
		leafL, leafR = "<", ">"
	}
	stem := 3
	if ph.Traits[LocusHeight] == Loci[LocusHeight].DomTrait {
		stem = 5
	}
	for i := 0; i < stem; i++ {
		if i == 1 || (stem == 5 && i == 3) {
			lines = append(lines, "    "+leafL+"--|--"+leafR)
		} else {
			lines = append(lines, "       |")
		}
	}
	lines = append(lines, "      \\|/")
	lines = append(lines, "   ___/___\\___")
	return strings.Join(lines, "\n")
}
