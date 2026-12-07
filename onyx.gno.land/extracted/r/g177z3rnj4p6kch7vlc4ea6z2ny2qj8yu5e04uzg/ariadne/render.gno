package ariadne

import (
	"strconv"
	"strings"

	"gno.land/p/moul/md/v0"
	"gno.land/p/nt/mux/v0"
)

// router is initialised lazily through a package-level var so this
// file does not need an init() of its own (registry.gno already has
// one, and declaring init(cur realm) alongside init() in the same
// package is awkward).
var router = func() *mux.Router {
	r := mux.NewRouter()
	r.HandleFunc("", renderHome)
	r.HandleFunc("pkg/*", renderPackage)
	r.HandleFunc("check/*", renderCheck)
	r.HandleFunc("family/*", renderFamily)
	r.HandleFunc("following/*", renderFollowing)
	return r
}()

// Render is the on-chain UI. gnoweb calls it with the suffix after the
// realm path; sections 4.4 and 7.6 of the spec specify the routes.
func Render(path string) string {
	return router.Render(path)
}

// --- home -----------------------------------------------------------------

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString(md.H1("Ariadne"))
	b.WriteString("Dependency and version tracker for gno.land.\n\n")

	// Stats strip (4 cells)
	b.WriteString(md.Bold("Packages"))
	b.WriteString(": " + strconv.FormatInt(totalPackages, 10) + " · ")
	b.WriteString(md.Bold("Import links"))
	b.WriteString(": " + strconv.FormatInt(totalLinks, 10) + " · ")
	b.WriteString(md.Bold("Families"))
	b.WriteString(": " + strconv.Itoa(families.Size()) + " · ")
	b.WriteString(md.Bold("Last synced"))
	b.WriteString(": block " + md.InlineCode("#"+strconv.FormatInt(lastSyncedBlock, 10)) + "\n\n")

	// New versions
	b.WriteString(md.H2("New versions"))
	rows := collectNewVersions(10)
	if len(rows) == 0 {
		b.WriteString("_No new versions have been seen yet._\n\n")
	} else {
		b.WriteString("| Family | From | To | Dependents | Block |\n")
		b.WriteString("|---|---|---|---|---|\n")
		for _, r := range rows {
			b.WriteString("| " + md.InlineCode(r.base) + " | ")
			b.WriteString("v" + strconv.Itoa(r.from) + " | ")
			b.WriteString(md.Bold("v"+strconv.Itoa(r.to)) + " | ")
			b.WriteString(strconv.Itoa(r.dependents) + " | ")
			b.WriteString("#" + strconv.FormatInt(r.block, 10) + " |\n")
		}
		b.WriteString("\n")
	}

	// Most imported
	b.WriteString(md.H2("Most imported"))
	most := collectMostImported(10)
	if len(most) == 0 {
		b.WriteString("_Nothing indexed yet._\n\n")
	} else {
		b.WriteString("| Package | Importers |\n|---|---|\n")
		for _, m := range most {
			b.WriteString("| " + pkgLink(m.path) + " | " + strconv.Itoa(m.count) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString(md.H2("Check a realm"))
	b.WriteString("Append a path after `check/` to see whether a realm is on the latest version of each of its imports. Example:\n\n")
	b.WriteString(md.InlineCode(":check/gno.land/r/demo/counter") + "\n\n")

	b.WriteString(md.HorizontalRule())
	b.WriteString(md.Italic("Reads public chain data from gno.land · Not affiliated with Gno.land"))
	res.Write(b.String())
}

// --- package detail -------------------------------------------------------

func renderPackage(res *mux.ResponseWriter, req *mux.Request) {
	path := req.GetVar("*")
	pkg, ok := getPackage(path)
	if !ok {
		res.Write(md.H1("Not indexed"))
		res.Write("The crawler has not yet seen " + md.InlineCode(path) + ".\n\n")
		res.Write(md.Link("← Home", ":") + "\n")
		return
	}

	var b strings.Builder
	b.WriteString(md.H1(path))
	b.WriteString(md.Bold("Kind") + ": " + pkg.Kind + " · ")
	b.WriteString(md.Bold("Family") + ": " + familyLink(pkg.Family) + " · ")
	if pkg.Version >= 0 {
		b.WriteString(md.Bold("Version") + ": v" + strconv.Itoa(pkg.Version))
	} else {
		b.WriteString(md.Bold("Version") + ": _unversioned_")
	}
	b.WriteString("\n\n")
	if pkg.Deployer != "" {
		b.WriteString(md.Bold("Deployer") + ": " + md.InlineCode(pkg.Deployer.String()) + " · ")
	}
	b.WriteString(md.Bold("Block") + ": #" + strconv.FormatInt(pkg.Block, 10) + "\n\n")

	// Outdated notice: if the family has a newer version
	if pkg.Version >= 0 {
		if f, ok := getFamily(pkg.Family); ok && f.Latest > pkg.Version {
			b.WriteString(md.Blockquote(
				md.Bold("Newer version: v"+strconv.Itoa(f.Latest)) +
					" was published at block #" +
					strconv.FormatInt(f.LatestBlock, 10) + ".",
			))
			b.WriteString("\n")
		}
	}

	// Imports
	b.WriteString(md.H2("Imports"))
	if len(pkg.Imports) == 0 {
		b.WriteString("_No imports._\n\n")
	} else {
		b.WriteString("| Import | Status |\n|---|---|\n")
		for _, imp := range pkg.Imports {
			b.WriteString("| " + pkgLink(imp) + " | " + statusLabel(imp) + " |\n")
		}
		b.WriteString("\n")
	}

	// Imported by
	b.WriteString(md.H2("Imported by"))
	set := loadImporterSet(path)
	if set == nil || set.Size() == 0 {
		b.WriteString("_Nothing imports this yet._\n\n")
	} else {
		total := set.Size()
		b.WriteString("| Importer |\n|---|\n")
		shown := 0
		set.IterateByOffset(0, 20, func(k string, _ any) bool {
			b.WriteString("| " + pkgLink(k) + " |\n")
			shown++
			return false
		})
		b.WriteString("\n")
		if total > shown {
			b.WriteString(md.Italic("Showing "+strconv.Itoa(shown)+" of "+strconv.Itoa(total)+".") + "\n\n")
		}
	}

	// Version family
	if f, ok := getFamily(pkg.Family); ok {
		b.WriteString(md.H2("Version family"))
		for i := len(f.Versions) - 1; i >= 0; i-- {
			v := f.Versions[i]
			line := "- " + pkgLink(f.Base+"/v"+strconv.Itoa(v))
			if v == f.Latest {
				line += " · " + md.Bold("Latest")
			}
			if v == pkg.Version {
				line += " · " + md.Italic("you are here")
			}
			b.WriteString(line + "\n")
		}
		b.WriteString("\n")
	}

	b.WriteString(md.Link("Check this realm →", ":check/"+path) + " · ")
	b.WriteString(md.Link("← Home", ":"))
	res.Write(b.String())
}

// --- check ----------------------------------------------------------------

func renderCheck(res *mux.ResponseWriter, req *mux.Request) {
	path := req.GetVar("*")
	pkg, ok := getPackage(path)
	if !ok {
		res.Write(md.H1("Not indexed"))
		res.Write("The crawler has not yet seen " + md.InlineCode(path) + ". Nothing to check.\n")
		return
	}

	type row struct {
		imp    string
		family string
		ver    int
		latest int
		behind bool
		via    string
		stdlib bool
	}
	var rows []row
	seen := map[string]bool{}
	behindCount := 0
	type todo struct {
		p     string
		depth int
		via   string
	}
	queue := make([]todo, 0, len(pkg.Imports))
	for _, imp := range pkg.Imports {
		queue = append(queue, todo{p: imp, depth: 1, via: "direct"})
	}
	for len(queue) > 0 {
		head := queue[0]
		queue = queue[1:]
		if seen[head.p] {
			continue
		}
		seen[head.p] = true
		r := row{imp: head.p, via: head.via}
		if isStdlib(head.p) {
			r.stdlib = true
			r.ver, r.latest = -1, -1
			rows = append(rows, r)
			continue
		}
		fam, ver := parseVersion(head.p)
		r.family = fam
		r.ver = ver
		r.latest = ver
		if f, ok := getFamily(fam); ok {
			r.latest = f.Latest
			if ver >= 0 && f.Latest > ver {
				r.behind = true
				behindCount++
			}
		}
		rows = append(rows, r)
		if head.depth >= 3 {
			continue
		}
		if dep, ok := getPackage(head.p); ok {
			via := head.via
			if via == "direct" {
				via = head.p
			}
			for _, sub := range dep.Imports {
				if seen[sub] {
					continue
				}
				queue = append(queue, todo{p: sub, depth: head.depth + 1, via: via})
			}
		}
	}

	var b strings.Builder
	b.WriteString(md.H1("Check: " + path))
	b.WriteString(md.Bold(strconv.Itoa(behindCount)+" of "+strconv.Itoa(len(rows))+" imports behind"))
	b.WriteString(" · checked at block #" + strconv.FormatInt(lastSyncedBlock, 10) + "\n\n")

	b.WriteString("| Import | Status | Via |\n|---|---|---|\n")
	for _, r := range rows {
		status := "✓ up to date"
		if r.stdlib {
			status = "_stdlib_"
		} else if r.behind {
			status = md.Bold("behind → v" + strconv.Itoa(r.latest))
		} else if r.ver < 0 {
			status = "_unversioned_"
		}
		via := r.via
		if via != "direct" {
			via = "through " + md.InlineCode(via)
		}
		b.WriteString("| " + pkgLink(r.imp) + " | " + status + " | " + via + " |\n")
	}
	b.WriteString("\n" + md.Link("← Home", ":"))
	res.Write(b.String())
}

// --- following ------------------------------------------------------------

func renderFollowing(res *mux.ResponseWriter, req *mux.Request) {
	addr := req.GetVar("*")
	set := loadFollowingSet(addr)
	var b strings.Builder
	b.WriteString(md.H1("Following"))
	b.WriteString(md.Bold("Address") + ": " + md.InlineCode(addr))
	b.WriteString(" · " + md.Bold("Following") + ": " + strconv.Itoa(set.Size()) + "\n\n")

	if set.Size() == 0 {
		b.WriteString("_This address is not following anything._\n")
		res.Write(b.String())
		return
	}

	b.WriteString("| Family | Latest | At block | Status |\n|---|---|---|---|\n")
	set.Iterate("", "", func(k string, _ any) bool {
		fam, ok := getFamily(k)
		latest := "—"
		block := "—"
		status := "_no releases yet_"
		if ok {
			latest = "v" + strconv.Itoa(fam.Latest)
			block = "#" + strconv.FormatInt(fam.LatestBlock, 10)
			status = md.Bold(latest) + " live"
		}
		b.WriteString("| " + familyLink(k) + " | " + latest + " | " + block + " | " + status + " |\n")
		return false
	})
	b.WriteString("\n" + md.Link("← Home", ":"))
	res.Write(b.String())
}

// --- family ---------------------------------------------------------------

func renderFamily(res *mux.ResponseWriter, req *mux.Request) {
	base := req.GetVar("*")
	f, ok := getFamily(base)
	if !ok {
		res.Write(md.H1("Unknown family"))
		res.Write(md.InlineCode(base) + " has no indexed versions.\n")
		return
	}
	var b strings.Builder
	b.WriteString(md.H1("Family: " + base))
	b.WriteString(md.Bold("Latest") + ": v" + strconv.Itoa(f.Latest))
	b.WriteString(" · " + md.Bold("Versions") + ": " + strconv.Itoa(len(f.Versions)) + "\n\n")

	b.WriteString("| Version | Block | Dependents |\n|---|---|---|\n")
	for i := len(f.Versions) - 1; i >= 0; i-- {
		v := f.Versions[i]
		vpath := base + "/v" + strconv.Itoa(v)
		block := "-"
		if p, ok := getPackage(vpath); ok {
			block = "#" + strconv.FormatInt(p.Block, 10)
		}
		dependents := strconv.Itoa(importerCount(vpath))
		b.WriteString("| " + pkgLink(vpath) + " | " + block + " | " + dependents + " |\n")
	}
	b.WriteString("\n" + md.Link("← Home", ":"))
	res.Write(b.String())
}

// --- helpers --------------------------------------------------------------

// pkgLink returns a Markdown link for the given package path. gno.land/*
// paths link to the pkg/<path> route; stdlib imports are rendered as
// inline code with no link (nothing on this realm to link to).
func pkgLink(path string) string {
	if isStdlib(path) {
		return md.InlineCode(path)
	}
	return md.Link(md.InlineCode(path), ":pkg/"+path)
}

func familyLink(base string) string {
	return md.Link(md.InlineCode(base), ":family/"+base)
}

// statusLabel renders the status chip for an import on the package
// detail page: "✓ up to date" for a current gno.land import, "vN
// available" for a behind one, and "stdlib" for a stdlib import. For
// an unversioned gno.land import we say so explicitly.
func statusLabel(imp string) string {
	if isStdlib(imp) {
		return "_stdlib_"
	}
	fam, ver := parseVersion(imp)
	f, ok := getFamily(fam)
	if !ok || ver < 0 {
		return "unversioned"
	}
	if f.Latest > ver {
		return md.Bold("v" + strconv.Itoa(f.Latest) + " available")
	}
	return "✓ up to date"
}

// collectNewVersions / collectMostImported mirror the JSON helpers of
// the same shape. Keeping them close to render keeps the UI free of
// JSON parsing; the JSON entry points re-use parseVersion / family
// state directly and so stay in sync.

type newVersionRow struct {
	base       string
	from, to   int
	block      int64
	dependents int
}

func collectNewVersions(limit int) []newVersionRow {
	var rows []newVersionRow
	families.Iterate("", "", func(_ string, v any) bool {
		f := v.(*Family)
		if len(f.Versions) < 2 || f.Latest < 1 {
			return false
		}
		prev := f.Versions[len(f.Versions)-2]
		rows = append(rows, newVersionRow{
			base:       f.Base,
			from:       prev,
			to:         f.Latest,
			block:      f.LatestBlock,
			dependents: importerCount(f.Base + "/v" + strconv.Itoa(prev)),
		})
		return false
	})
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rows[j].block > rows[j-1].block; j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) > limit {
		rows = rows[:limit]
	}
	return rows
}

type mostRow struct {
	path  string
	count int
}

func collectMostImported(limit int) []mostRow {
	var rows []mostRow
	importedBy.Iterate("", "", func(k string, v any) bool {
		if set, ok := v.(interface{ Size() int }); ok {
			n := set.Size()
			if n == 0 {
				return false
			}
			rows = append(rows, mostRow{path: k, count: n})
		}
		return false
	})
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rows[j].count > rows[j-1].count; j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) > limit {
		rows = rows[:limit]
	}
	return rows
}
