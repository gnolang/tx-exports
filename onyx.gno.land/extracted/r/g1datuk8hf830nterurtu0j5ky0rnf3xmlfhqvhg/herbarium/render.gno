package herbarium

import (
	"strconv"
	"strings"

	"gno.land/p/g1datuk8hf830nterurtu0j5ky0rnf3xmlfhqvhg/genetics"
)

// Render routes gnoweb pages:
//
//	""              -> home: intro + the whole collection
//	"specimen/<id>" -> one specimen's card (portrait, traits, lineage)
//	"tree/<id>"     -> one specimen's family tree (ancestors + descendants)
//	"learn"         -> how heredity works here, with worked Punnett squares
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "learn":
		return renderLearn()
	case strings.HasPrefix(path, "specimen/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "specimen/"))
		if err != nil || id < 0 || id >= len(specimens) {
			return "# 404\n\nNo such specimen. [Back to the herbarium](" + RealmPath + ")"
		}
		return renderSpecimen(specimens[id])
	case strings.HasPrefix(path, "tree/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "tree/"))
		if err != nil || id < 0 || id >= len(specimens) {
			return "# 404\n\nNo such specimen. [Back to the herbarium](" + RealmPath + ")"
		}
		return renderTree(specimens[id])
	default:
		return "# 404\n\nUnknown page. [Back to the herbarium](" + RealmPath + ")"
	}
}

func specimenLink(sp *Specimen) string {
	return "[" + sp.Name + "](" + RealmPath + ":specimen/" + strconv.Itoa(sp.ID) + ")"
}

func shortAddr(addr string) string {
	if len(addr) <= 16 {
		return addr
	}
	return addr[:10] + "..." + addr[len(addr)-4:]
}

func maxGeneration() int {
	max := 0
	for _, sp := range specimens {
		if sp.Generation > max {
			max = sp.Generation
		}
	}
	return max
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Mendel's Herbarium\n\n")
	sb.WriteString("A living herbarium on-chain, where plants are **bred, not minted**. ")
	sb.WriteString("Every specimen carries real genes - four loci with dominant/recessive expression - ")
	sb.WriteString("and every cross is computed by a Punnett-square inheritance engine running in a pure Gno package. ")
	sb.WriteString("No two crosses are alike, and recessive traits hide in carriers until the right cross reveals them.\n\n")
	sb.WriteString("**Specimens:** " + strconv.Itoa(len(specimens)) +
		" · **Generations so far:** " + strconv.Itoa(maxGeneration()) + "\n\n")
	sb.WriteString("[How heredity works here](" + RealmPath + ":learn) · ")
	sb.WriteString("Germinate your own from the **Actions** tab (`Germinate`), then `Cross` two specimens to breed.\n\n")
	if len(specimens) == 0 {
		sb.WriteString("The garden is empty. Be the first to germinate a specimen.\n")
		return sb.String()
	}
	sb.WriteString("## The collection\n\n")
	sb.WriteString("| # | Specimen | Latin name | Phenotype | Gen | Keeper | Pollen |\n")
	sb.WriteString("|---|----------|-----------|-----------|-----|--------|--------|\n")
	for _, sp := range specimens {
		pollen := "closed"
		if sp.Open {
			pollen = "open"
		}
		sb.WriteString("| " + strconv.Itoa(sp.ID) + " | " + specimenLink(sp) + " | *" + sp.Latin + "* | " +
			genetics.Express(sp.Genotype).Summary() + " | " + strconv.Itoa(sp.Generation) + " | " +
			shortAddr(sp.Owner) + " | " + pollen + " |\n")
	}
	sb.WriteString("\nOpen a specimen to see its portrait, genotype and family tree.\n")
	return sb.String()
}

func renderSpecimen(sp *Specimen) string {
	ph := genetics.Express(sp.Genotype)
	var sb strings.Builder
	sb.WriteString("# #" + strconv.Itoa(sp.ID) + " " + sp.Name + " - *" + sp.Latin + "*\n\n")
	sb.WriteString("```\n" + genetics.ASCIIPlant(sp.Genotype) + "\n```\n\n")
	sb.WriteString("**" + ph.Summary() + "**\n\n")
	sb.WriteString("| Trait | Genotype | Expressed | Notes |\n")
	sb.WriteString("|-------|----------|-----------|-------|\n")
	for i := 0; i < genetics.NumLoci; i++ {
		note := ""
		switch {
		case sp.Genotype.IsCarrier(i):
			note = "carrier - hides a recessive allele"
		case sp.Genotype.IsHomozygous(i) && sp.Genotype.Pairs[i][0] == genetics.Loci[i].Dominant:
			note = "homozygous dominant"
		case sp.Genotype.IsHomozygous(i):
			note = "homozygous recessive"
		}
		sb.WriteString("| " + genetics.Loci[i].Trait + " | " + sp.Genotype.LocusPair(i) + " | " +
			ph.Traits[i] + " | " + note + " |\n")
	}
	sb.WriteString("\n- **Full genotype:** " + sp.Genotype.String() + "\n")
	sb.WriteString("- **Generation:** " + strconv.Itoa(sp.Generation) + "\n")
	sb.WriteString("- **Keeper:** " + sp.Owner + "\n")
	sb.WriteString("- **Born at block:** " + strconv.FormatInt(sp.Born, 10) + "\n")
	if sp.Open {
		sb.WriteString("- **Pollination:** open - other keepers may cross with this specimen as the pollen parent\n")
	} else {
		sb.WriteString("- **Pollination:** closed\n")
	}
	sb.WriteString("\n## Lineage\n\n")
	if sp.MotherID < 0 {
		sb.WriteString("A founder, germinated from seed.\n\n")
	} else {
		sb.WriteString("- Mother: #" + strconv.Itoa(sp.MotherID) + " " + specimenLink(specimens[sp.MotherID]) + "\n")
		sb.WriteString("- Father: #" + strconv.Itoa(sp.FatherID) + " " + specimenLink(specimens[sp.FatherID]) + "\n\n")
	}
	kids := childrenOf(sp.ID)
	if len(kids) == 0 {
		sb.WriteString("No offspring yet.\n\n")
	} else {
		sb.WriteString("Offspring (" + strconv.Itoa(len(kids)) + "):\n\n")
		for _, kid := range kids {
			sb.WriteString("- #" + strconv.Itoa(kid) + " " + specimenLink(specimens[kid]) + "\n")
		}
		sb.WriteString("\n")
	}
	sb.WriteString("[Family tree](" + RealmPath + ":tree/" + strconv.Itoa(sp.ID) + ") · [Back to the herbarium](" + RealmPath + ")\n")
	return sb.String()
}

// --- family tree ---

const treeMaxDepth = 6

func ancestorLines(sp *Specimen, depth int, prefix string, isLast bool, budget *int, sb *strings.Builder) {
	if *budget <= 0 {
		return
	}
	*budget--
	connector := "|- "
	childPrefix := prefix + "|  "
	if isLast {
		connector = "`- "
		childPrefix = prefix + "   "
	}
	if depth == 0 {
		sb.WriteString(sp.Name + " (#" + strconv.Itoa(sp.ID) + ", gen " + strconv.Itoa(sp.Generation) + ")\n")
	} else {
		sb.WriteString(prefix + connector + sp.Name + " (#" + strconv.Itoa(sp.ID) + ", gen " + strconv.Itoa(sp.Generation) + ")\n")
	}
	if sp.MotherID < 0 || depth >= treeMaxDepth {
		return
	}
	m := specimens[sp.MotherID]
	f := specimens[sp.FatherID]
	nextPrefix := childPrefix
	if depth == 0 {
		nextPrefix = ""
	}
	sb.WriteString(nextPrefix + "|  mother:\n")
	ancestorLines(m, depth+1, nextPrefix, false, budget, sb)
	sb.WriteString(nextPrefix + "|  father:\n")
	ancestorLines(f, depth+1, nextPrefix, true, budget, sb)
}

func descendantLines(sp *Specimen, depth int, prefix string, isLast bool, budget *int, sb *strings.Builder) {
	if *budget <= 0 {
		return
	}
	*budget--
	connector := "|- "
	childPrefix := prefix + "|  "
	if isLast {
		connector = "`- "
		childPrefix = prefix + "   "
	}
	label := sp.Name + " (#" + strconv.Itoa(sp.ID) + ", gen " + strconv.Itoa(sp.Generation) + ") - " +
		genetics.Express(sp.Genotype).Summary()
	if depth == 0 {
		sb.WriteString(label + "\n")
	} else {
		sb.WriteString(prefix + connector + label + "\n")
	}
	if depth >= treeMaxDepth {
		return
	}
	kids := childrenOf(sp.ID)
	for i, kid := range kids {
		nextPrefix := childPrefix
		if depth == 0 {
			nextPrefix = ""
		}
		descendantLines(specimens[kid], depth+1, nextPrefix, i == len(kids)-1, budget, sb)
	}
}

func renderTree(sp *Specimen) string {
	var sb strings.Builder
	sb.WriteString("# Family tree of #" + strconv.Itoa(sp.ID) + " " + sp.Name + "\n\n")
	sb.WriteString("## Ancestors\n\n```\n")
	budget := 64
	ancestorLines(sp, 0, "", true, &budget, &sb)
	sb.WriteString("```\n\n## Descendants\n\n```\n")
	budget = 64
	descendantLines(sp, 0, "", true, &budget, &sb)
	sb.WriteString("```\n\n")
	sb.WriteString("[Specimen card](" + RealmPath + ":specimen/" + strconv.Itoa(sp.ID) + ") · [Back to the herbarium](" + RealmPath + ")\n")
	return sb.String()
}

// --- the heredity explainer ---

func renderLearn() string {
	var sb strings.Builder
	sb.WriteString("# How heredity works here\n\n")
	sb.WriteString("Every specimen carries four genes (loci). Each gene has two copies - alleles - ")
	sb.WriteString("one inherited from each parent. A **dominant** allele (capital letter) shows its trait ")
	sb.WriteString("even in a single copy; a **recessive** allele (lowercase) only shows when both copies are recessive. ")
	sb.WriteString("A specimen with one of each is a **carrier**: it looks dominant but can pass the hidden trait on.\n\n")
	sb.WriteString("| Locus | Alleles | Dominant trait | Recessive trait |\n")
	sb.WriteString("|-------|---------|----------------|-----------------|\n")
	for i := 0; i < genetics.NumLoci; i++ {
		loc := genetics.Loci[i]
		sb.WriteString("| " + loc.Trait + " | " + string(loc.Dominant) + " / " + string(loc.Recessive) +
			" | " + loc.DomTrait + " | " + loc.RecTrait + " |\n")
	}

	// Worked example 1: the monohybrid cross Pp x Pp.
	het := genetics.ParseGenotype("PpTtRrEe")
	sb.WriteString("\n## Example 1 - two carriers cross: Pp x Pp (flower colour)\n\n")
	sb.WriteString("A **Punnett square** lays out every gamete combination - one allele from each parent per box:\n\n")
	sb.WriteString("```\n" + genetics.PunnettSquare(het, het, genetics.LocusColour) + "\n```\n\n")
	dom, rec := genetics.LocusPhenotypeCounts(het, het, genetics.LocusColour)
	sb.WriteString("Each of the four boxes is equally likely: 3 of 4 children show the dominant trait, ")
	sb.WriteString("1 of 4 the recessive - the classic **" + genetics.RatioString(dom, rec) + "** ratio. ")
	sb.WriteString("This is the famous moment in Mendel's pea experiments: two purple parents, one white child.\n")

	// Worked example 2: the dihybrid cross PpTt x PpTt.
	di := genetics.ParseGenotype("PpTtRREE")
	counts := genetics.SortedCounts(genetics.ExpectedPhenotypeCounts(di, di))
	sb.WriteString("\n## Example 2 - the dihybrid cross: PpTt x PpTt\n\n")
	sb.WriteString("With two genes assorting independently, the expected offspring (out of 256 equally likely combinations) are:\n\n")
	for _, c := range counts {
		g := genetics.GCD(c.Count, 256)
		sb.WriteString("- **" + strconv.Itoa(c.Count/g) + "/" + strconv.Itoa(256/g) + "** " +
			strings.ReplaceAll(c.Key, "|", ", ") + "\n")
	}
	sb.WriteString("\nThat is the classic **9:3:3:1** ratio.\n")

	// Worked example 3: the test cross.
	test := genetics.ParseGenotype("ppTTRREE")
	sb.WriteString("\n## Example 3 - the test cross: Pp x pp\n\n")
	sb.WriteString("Crossing a carrier with a homozygous recessive reveals what the carrier hides: ")
	dom2, rec2 := genetics.LocusPhenotypeCounts(het, test, genetics.LocusColour)
	sb.WriteString("half the children show each trait - a **" + genetics.RatioString(dom2, rec2) + "** ratio.\n\n")
	sb.WriteString("Every cross in this herbarium is computed exactly this way, on-chain, by the genetics package. ")
	sb.WriteString("Germinate a founder, watch for carriers, and plan your crosses.\n\n")
	sb.WriteString("[Back to the herbarium](" + RealmPath + ")\n")
	return sb.String()
}
