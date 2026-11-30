package lineage

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1245z2040e30jx70d3t0e8ufycvxjmuz3mj9lle/stemma/fingerprint"
)

var selfWeb string // this realm's gnoweb path, e.g. /r/stemma/lineage

func init() {
	selfWeb = webPath(unsafe.CurrentRealm().PkgPath())
}

// Render serves the home page for "" and a realm page for a package path,
// e.g. /r/stemma/lineage:gno.land/r/alice/dice.
func Render(path string) string {
	path = strings.TrimSpace(path)
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "fp/") {
		return renderFP("sf1:" + strings.TrimPrefix(path, "fp/"))
	}
	if !strings.HasPrefix(path, "gno.land/") {
		path = "gno.land/" + strings.TrimPrefix(path, "/")
	}
	return renderPath(path)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Stemma\n\n")
	b.WriteString("Which realms were copied from which, and what each copy changed.\n\n")
	b.WriteString("A one-click `$play` fork looks exactly like the realm it came from. ")
	b.WriteString("Stemma records the family line, the fingerprint of each package's source, ")
	b.WriteString("and the lines a fork changed, so you can see them before you send coins.\n\n")
	b.WriteString(itoa(edges.Size()) + " recorded edges · " + itoa(nDeclared) + " declared by the realm itself · ")
	b.WriteString(itoa(nObserved) + " reader observations · " + itoa(fpClaims.Size()) + " packages fingerprinted\n\n")

	b.WriteString("## Look up a realm\n\n")
	b.WriteString("Add the package path after a colon: [" + selfWeb + ":gno.land/r/demo/...](" + selfWeb + ":gno.land/r/demo/boards)\n\n")

	b.WriteString("## Recent\n\n")
	if len(recent) == 0 {
		b.WriteString("Nothing recorded yet.\n\n")
	}
	for i := len(recent) - 1; i >= 0; i-- {
		v, ok := lookup(&edges, recent[i])
		if !ok {
			continue
		}
		e := v.(*Edge)
		b.WriteString("- " + link(e.Child) + " ← " + link(e.Parent) + " · " + edgeSummary(e) + "\n")
	}

	b.WriteString("\n## Declare your parent\n\n")
	b.WriteString("If your realm started as someone else's, say so from `init`. The VM tells Stemma which realm is calling, so nobody can declare on your behalf.\n\n")
	b.WriteString("```go\nimport \"" + strings.TrimPrefix(selfWeb, "/") + "\"\n\nfunc init() {\n\tlineage.Declare(cross, \"gno.land/r/alice/dice\", \"house edge 2% -> 3%\")\n}\n```\n\n")
	b.WriteString("Note: replace the import with this realm's full path, `gno.land" + selfWeb + "`.\n\n")

	b.WriteString("## Check any record yourself\n\n")
	b.WriteString("Every observation is recomputable from public source:\n\n")
	b.WriteString("```\nstemma diff <child> <parent>\n```\n\n")
	b.WriteString("Readers who report different fingerprints mark the edge **disputed**. Source on gno.land never changes, so at least one of them is wrong, and anyone can tell which.\n")
	return b.String()
}

func renderPath(path string) string {
	var b strings.Builder
	b.WriteString("# " + path + "\n\n")
	b.WriteString("[Source](" + webPath(path) + "$source) · [Stemma home](" + selfWeb + ")\n\n")

	fp, n, disputed := FingerprintOf(path)
	switch {
	case disputed:
		b.WriteString("**Fingerprint disputed:** readers reported different fingerprints for this package.\n\n")
		writeClaims(&b, path)
	case fp != "":
		b.WriteString("**Fingerprint** `" + fingerprint.Short(fp) + "` · agreed by " + plural(n, "reader") + "\n\n")
		same := SameSource(fp)
		others := []string{}
		for _, p := range same {
			if p != path {
				others = append(others, p)
			}
		}
		if len(others) > 0 {
			b.WriteString("**Same source as** (identical code under another path): ")
			for i, p := range others {
				if i > 0 {
					b.WriteString(", ")
				}
				b.WriteString(link(p))
			}
			b.WriteString("\n\n")
		}
	default:
		b.WriteString("No reader has fingerprinted this package yet.\n\n")
	}

	parents := Parents(path)
	b.WriteString("## Derived from\n\n")
	if len(parents) == 0 {
		b.WriteString("No recorded parent.\n\n")
	}
	for _, p := range parents {
		e := getEdge(path, p)
		b.WriteString("### " + link(p) + "\n\n")
		b.WriteString(edgeSummary(e) + "\n\n")
		writeEdgeDetail(&b, e)
	}

	children := Children(path)
	b.WriteString("## Derived by\n\n")
	if len(children) == 0 {
		b.WriteString("No recorded children.\n")
	}
	for _, c := range children {
		e := getEdge(c, path)
		b.WriteString("- " + link(c) + " · " + edgeSummary(e) + " · [details](" + selfWeb + ":" + c + ")\n")
	}
	return b.String()
}

func renderFP(fp string) string {
	if !fingerprint.Valid(fp) {
		return "# Invalid fingerprint\n"
	}
	var b strings.Builder
	b.WriteString("# Fingerprint `" + fingerprint.Short(fp) + "`\n\n")
	for _, p := range SameSource(fp) {
		b.WriteString("- " + link(p) + "\n")
	}
	return b.String()
}

func edgeSummary(e *Edge) string {
	status, n := Status(e.Child, e.Parent)
	s := ""
	switch status {
	case "declared":
		s = "**declared by the realm**, not yet read"
	case "copy":
		s = "**copy**: identical source"
	case "observed":
		o := firstObservation(e)
		s = "**fork**: " + pct(o.SimilarityBP) + " of the parent kept, +" + itoa(o.Added) + " −" + itoa(o.Removed) + " lines"
	case "disputed":
		s = "**disputed**: readers disagree"
	}
	if status != "declared" {
		s += " · " + plural(n, "reader")
		if e.Declared != nil {
			s += " · declared by the realm"
		} else {
			s += " · not declared by the realm"
		}
	}
	return s
}

func writeEdgeDetail(b *strings.Builder, e *Edge) {
	if e.Declared != nil {
		b.WriteString("- The realm declared this parent at block " + i64(e.Declared.Height))
		if e.Declared.Note != "" {
			b.WriteString(": `" + e.Declared.Note + "`")
		}
		b.WriteString("\n")
	}
	e.readers.Iterate("", "", func(_ string, v any) bool {
		o := v.(*Observation)
		b.WriteString("- Reader `" + shortAddr(o.Reader.String()) + "` at block " + i64(o.Height) + ": child `" +
			fingerprint.Short(o.ChildFP) + "`, parent `" + fingerprint.Short(o.ParentFP) + "`\n")
		for _, nt := range o.Notable {
			b.WriteString("  - `" + nt + "`\n")
		}
		return false
	})
	b.WriteString("\nRecompute: `stemma diff " + e.Child + " " + e.Parent + "`\n\n")
}

func writeClaims(b *strings.Builder, path string) {
	v, ok := lookup(&fpClaims, path)
	if !ok {
		return
	}
	v.(*avl.Tree).Iterate("", "", func(fp string, r any) bool {
		b.WriteString("- `" + fingerprint.Short(fp) + "` reported by " + plural(r.(*avl.Tree).Size(), "reader") + "\n")
		return false
	})
	b.WriteString("\n")
}

func firstObservation(e *Edge) *Observation {
	var o *Observation
	e.readers.Iterate("", "", func(_ string, v any) bool {
		o = v.(*Observation)
		return true
	})
	return o
}

func link(path string) string {
	return "[" + strings.TrimPrefix(path, "gno.land") + "](" + selfWeb + ":" + path + ")"
}

func webPath(pkgPath string) string { return strings.TrimPrefix(pkgPath, "gno.land") }

func shortAddr(a string) string {
	if len(a) < 14 {
		return a
	}
	return a[:8] + "…" + a[len(a)-4:]
}

func pct(bp int) string {
	return itoa(bp/100) + "." + itoa((bp%100)/10) + "%"
}

func plural(n int, word string) string {
	if n == 1 {
		return "1 " + word
	}
	return itoa(n) + " " + word + "s"
}

func itoa(n int) string  { return strconv.Itoa(n) }
func i64(n int64) string { return strconv.FormatInt(n, 10) }
