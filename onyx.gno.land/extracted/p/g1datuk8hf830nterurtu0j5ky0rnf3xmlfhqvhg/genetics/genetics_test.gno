package genetics

import (
	"strings"
	"testing"
)

func TestParseAndString(t *testing.T) {
	g := ParseGenotype("PpTtRrEe")
	if got := g.String(); got != "Pp Tt Rr Ee" {
		t.Fatalf("String() = %q, want %q", got, "Pp Tt Rr Ee")
	}
	if got := g.Compact(); got != "PpTtRrEe" {
		t.Fatalf("Compact() = %q, want %q", got, "PpTtRrEe")
	}
	// Normalisation: recessive-first input is reordered dominant-first.
	g2 := ParseGenotype("pPtTrReE")
	if got := g2.Compact(); got != "PpTtRrEe" {
		t.Fatalf("normalised Compact() = %q, want %q", got, "PpTtRrEe")
	}
}

func TestExpress(t *testing.T) {
	dom := Express(ParseGenotype("PPTTRREE"))
	if dom.Traits[LocusColour] != "Purple" || dom.Traits[LocusHeight] != "Tall" ||
		dom.Traits[LocusLeaf] != "Round leaves" || dom.Traits[LocusBloom] != "Spring bloom" {
		t.Fatalf("dominant phenotype wrong: %v", dom.Traits)
	}
	rec := Express(ParseGenotype("ppttrree"))
	if rec.Traits[LocusColour] != "White" || rec.Traits[LocusHeight] != "Short" ||
		rec.Traits[LocusLeaf] != "Pointed leaves" || rec.Traits[LocusBloom] != "Autumn bloom" {
		t.Fatalf("recessive phenotype wrong: %v", rec.Traits)
	}
	// Heterozygote expresses the dominant trait and is a carrier.
	het := ParseGenotype("PpTtRrEe")
	ph := Express(het)
	if ph.Traits[LocusColour] != "Purple" {
		t.Fatalf("heterozygote should express dominant trait, got %q", ph.Traits[LocusColour])
	}
	for i := 0; i < NumLoci; i++ {
		if !het.IsCarrier(i) {
			t.Fatalf("locus %d: heterozygote should be a carrier", i)
		}
		if het.IsHomozygous(i) {
			t.Fatalf("locus %d: heterozygote reported homozygous", i)
		}
	}
}

func TestPunnettCellsMonohybrid(t *testing.T) {
	a := ParseGenotype("PpTTRREE")
	b := ParseGenotype("PpTTRREE")
	cells := PunnettCells(a, b, LocusColour)
	want := [4]string{"PP", "Pp", "Pp", "pp"}
	for i, w := range want {
		got := string(cells[i][0]) + string(cells[i][1])
		if got != w {
			t.Fatalf("cell %d = %q, want %q", i, got, w)
		}
	}
}

// The classic monohybrid cross Aa x Aa: 3:1 phenotype ratio.
func TestRatioMonohybridAaAa(t *testing.T) {
	a := ParseGenotype("PpTTRREE")
	b := ParseGenotype("PpTTRREE")
	dom, rec := LocusPhenotypeCounts(a, b, LocusColour)
	if dom != 3 || rec != 1 {
		t.Fatalf("Aa x Aa locus counts = %d:%d, want 3:1", dom, rec)
	}
	counts := ExpectedPhenotypeCounts(a, b)
	total := 0
	for _, v := range counts {
		total += v
	}
	if total != 256 {
		t.Fatalf("counts sum = %d, want 256", total)
	}
	purple := counts["Purple|Tall|Round leaves|Spring bloom"]
	white := counts["White|Tall|Round leaves|Spring bloom"]
	if purple != 192 || white != 64 {
		t.Fatalf("Aa x Aa full counts = %d purple : %d white, want 192:64", purple, white)
	}
	if r := RatioString(purple, white); r != "3:1" {
		t.Fatalf("ratio = %q, want 3:1", r)
	}
}

// The classic dihybrid cross AaBb x AaBb: 9:3:3:1 phenotype ratio.
func TestRatioDihybridAaBbAaBb(t *testing.T) {
	a := ParseGenotype("PpTtRREE")
	b := ParseGenotype("PpTtRREE")
	counts := ExpectedPhenotypeCounts(a, b)
	want := map[string]int{
		"Purple|Tall|Round leaves|Spring bloom":  144, // 9/16
		"Purple|Short|Round leaves|Spring bloom": 48,  // 3/16
		"White|Tall|Round leaves|Spring bloom":   48,  // 3/16
		"White|Short|Round leaves|Spring bloom":  16,  // 1/16
	}
	if len(counts) != len(want) {
		t.Fatalf("dihybrid produced %d phenotypes, want %d: %v", len(counts), len(want), counts)
	}
	for k, w := range want {
		if counts[k] != w {
			t.Fatalf("count[%q] = %d, want %d (9:3:3:1 of 256)", k, counts[k], w)
		}
	}
}

// The classic test cross Aa x aa: 1:1 phenotype ratio.
func TestRatioTestCross(t *testing.T) {
	a := ParseGenotype("PpTTRREE")
	b := ParseGenotype("ppTTRREE")
	dom, rec := LocusPhenotypeCounts(a, b, LocusColour)
	if dom != 2 || rec != 2 {
		t.Fatalf("test cross locus counts = %d:%d, want 2:2", dom, rec)
	}
	if r := RatioString(dom, rec); r != "1:1" {
		t.Fatalf("test cross ratio = %q, want 1:1", r)
	}
	counts := ExpectedPhenotypeCounts(a, b)
	purple := counts["Purple|Tall|Round leaves|Spring bloom"]
	white := counts["White|Tall|Round leaves|Spring bloom"]
	if purple != 128 || white != 128 {
		t.Fatalf("test cross full counts = %d:%d, want 128:128", purple, white)
	}
}

func TestHomozygousCrosses(t *testing.T) {
	// PP x pp: every child is Pp, all purple.
	a := ParseGenotype("PPTTRREE")
	b := ParseGenotype("ppTTRREE")
	for _, cell := range PunnettCells(a, b, LocusColour) {
		if got := string(cell[0]) + string(cell[1]); got != "Pp" {
			t.Fatalf("PP x pp cell = %q, want Pp", got)
		}
	}
	counts := ExpectedPhenotypeCounts(a, b)
	if len(counts) != 1 || counts["Purple|Tall|Round leaves|Spring bloom"] != 256 {
		t.Fatalf("PP x pp should give one phenotype at 256, got %v", counts)
	}
	// pp x pp: all white.
	c := ParseGenotype("ppttrree")
	d := ParseGenotype("ppttrree")
	counts2 := ExpectedPhenotypeCounts(c, d)
	if len(counts2) != 1 || counts2["White|Short|Pointed leaves|Autumn bloom"] != 256 {
		t.Fatalf("pp x pp should give one recessive phenotype at 256, got %v", counts2)
	}
}

func TestCrossDeterminismAndInheritance(t *testing.T) {
	a := ParseGenotype("PpTtRrEe")
	b := ParseGenotype("PptTrReE")
	for seed := uint64(0); seed < 50; seed++ {
		c1 := Cross(a, b, NewRNG(seed))
		c2 := Cross(a, b, NewRNG(seed))
		if c1 != c2 {
			t.Fatalf("seed %d: cross not deterministic: %v vs %v", seed, c1, c2)
		}
		// Every child allele must come from the corresponding parent.
		for locus := 0; locus < NumLoci; locus++ {
			fromA := c1.Pairs[locus] // one allele from a, one from b (order normalised)
			_ = fromA
			alleles := map[byte]bool{}
			alleles[a.Pairs[locus][0]] = true
			alleles[a.Pairs[locus][1]] = true
			alleles[b.Pairs[locus][0]] = true
			alleles[b.Pairs[locus][1]] = true
			for _, al := range c1.Pairs[locus] {
				if !alleles[al] {
					t.Fatalf("seed %d locus %d: child allele %q not present in parents", seed, locus, al)
				}
			}
		}
	}
	// Over many seeds a Pp x Pp cross must produce all three genotypes.
	seen := map[string]bool{}
	for seed := uint64(0); seed < 200; seed++ {
		child := Cross(a, a, NewRNG(seed))
		seen[child.LocusPair(LocusColour)] = true
	}
	for _, w := range []string{"PP", "Pp", "pp"} {
		if !seen[w] {
			t.Fatalf("Pp x Pp over 200 seeds never produced %q", w)
		}
	}
}

func TestGenotypeFromSeed(t *testing.T) {
	g1 := GenotypeFromSeed(42)
	g2 := GenotypeFromSeed(42)
	if g1 != g2 {
		t.Fatalf("GenotypeFromSeed not deterministic: %v vs %v", g1, g2)
	}
	// Alleles are always valid symbols for their locus.
	for i := 0; i < NumLoci; i++ {
		for _, al := range g1.Pairs[i] {
			if al != Loci[i].Dominant && al != Loci[i].Recessive {
				t.Fatalf("locus %d: invalid allele %q", i, al)
			}
		}
	}
	// Different seeds explore the space.
	seen := map[string]bool{}
	for s := uint64(0); s < 100; s++ {
		seen[GenotypeFromSeed(s).Compact()] = true
	}
	if len(seen) < 20 {
		t.Fatalf("GenotypeFromSeed explored only %d genotypes over 100 seeds", len(seen))
	}
}

func TestRNGDeterminism(t *testing.T) {
	r1, r2 := NewRNG(7), NewRNG(7)
	for i := 0; i < 100; i++ {
		if r1.Next() != r2.Next() {
			t.Fatalf("RNG sequences diverged at step %d", i)
		}
	}
	r := NewRNG(1)
	for i := 0; i < 1000; i++ {
		v := r.Intn(4)
		if v < 0 || v >= 4 {
			t.Fatalf("Intn(4) out of range: %d", v)
		}
	}
	if SeedFromString("herbarium") != SeedFromString("herbarium") {
		t.Fatal("SeedFromString not deterministic")
	}
	if SeedFromString("a") == SeedFromString("b") {
		t.Fatal("SeedFromString collided on distinct short inputs")
	}
}

func TestLatinName(t *testing.T) {
	purple := ParseGenotype("PPTTRREE")
	n1 := LatinName(purple, 99)
	n2 := LatinName(purple, 99)
	if n1 != n2 {
		t.Fatalf("LatinName not deterministic: %q vs %q", n1, n2)
	}
	parts := strings.Split(n1, " ")
	if len(parts) != 2 {
		t.Fatalf("LatinName %q is not a binomial", n1)
	}
	found := false
	for _, e := range epithetsPurple {
		if parts[1] == e {
			found = true
		}
	}
	if !found {
		t.Fatalf("purple genotype got non-purple epithet in %q", n1)
	}
	white := ParseGenotype("ppTTRREE")
	nw := LatinName(white, 99)
	found = false
	for _, e := range epithetsWhite {
		if strings.Split(nw, " ")[1] == e {
			found = true
		}
	}
	if !found {
		t.Fatalf("white genotype got non-white epithet in %q", nw)
	}
}

func TestASCIIPlant(t *testing.T) {
	purpleTall := ASCIIPlant(ParseGenotype("PPTTRREE"))
	if !strings.Contains(purpleTall, "@") {
		t.Fatalf("purple plant should use @ petals:\n%s", purpleTall)
	}
	whiteShort := ASCIIPlant(ParseGenotype("ppttrree"))
	if strings.Contains(whiteShort, "@") {
		t.Fatalf("white plant should not use @ petals:\n%s", whiteShort)
	}
	if !strings.Contains(whiteShort, "o") {
		t.Fatalf("white plant should use o petals:\n%s", whiteShort)
	}
	tallLines := strings.Count(purpleTall, "\n")
	shortLines := strings.Count(whiteShort, "\n")
	if tallLines <= shortLines {
		t.Fatalf("tall plant (%d lines) should be taller than short plant (%d lines)", tallLines, shortLines)
	}
	round := ASCIIPlant(ParseGenotype("PPTTRREE"))
	if !strings.Contains(round, "()") {
		t.Fatalf("round-leaf plant should show () leaves:\n%s", round)
	}
	pointed := ASCIIPlant(ParseGenotype("PPTTrree"))
	if !strings.Contains(pointed, "<") || !strings.Contains(pointed, ">") {
		t.Fatalf("pointed-leaf plant should show <> leaves:\n%s", pointed)
	}
}

func TestPunnettSquareText(t *testing.T) {
	a := ParseGenotype("PpTTRREE")
	sq := PunnettSquare(a, a, LocusColour)
	for _, want := range []string{"PP", "Pp", "pp", "+-------+"} {
		if !strings.Contains(sq, want) {
			t.Fatalf("Punnett square missing %q:\n%s", want, sq)
		}
	}
}
