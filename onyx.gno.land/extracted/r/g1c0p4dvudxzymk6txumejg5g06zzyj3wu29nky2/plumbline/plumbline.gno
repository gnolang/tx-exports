// Package plumbline is the public desk for the Plumbline markdown linter.
//
// Anyone can paste the markdown a realm returns from Render and get a report.
// Lint is a read-only call that costs nothing to query. Check does the same
// and also keeps a short summary on the page, so teams can share a link to a
// result. The realm page also lints itself, as a live example.
package plumbline

import (
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"

	pl "gno.land/p/g1c0p4dvudxzymk6txumejg5g06zzyj3wu29nky2/plumbline/v0"
)

const (
	maxQueryBytes = 8192  // largest document Lint accepts (about 55k gas per byte)
	maxStoreBytes = 4096  // largest document Check accepts (keeps a call well inside the block gas limit)
	maxKept       = 25    // number of recent checks kept on the page
	maxIssuesKept = 15    // issues stored per check
)

type entry struct {
	id       int
	by       address
	height   int64
	bytes    int
	lines    int
	errors   int
	warnings int
	infos    int
	issues   []pl.Issue
}

var (
	entries  = avl.NewTree() // key: zero padded id -> *entry
	nextID   = 1
	total    int
	ruleHits = avl.NewTree() // rule id -> int
)

func key(id int) string { return ufmt.Sprintf("%08d", id) }

// Lint checks md and returns a plain text report. It changes no state, so it
// can be queried without sending a transaction.
func Lint(md string) string {
	if len(md) > maxQueryBytes {
		panic("document is larger than " + itoa(maxQueryBytes) + " bytes")
	}
	r := pl.Lint(md, pl.DefaultOptions())
	return r.Summary() + "\n" + r.String()
}

// Check lints md like Lint and records a summary on the realm page. It returns
// the report and the number of the new entry.
func Check(cur realm, md string) string {
	if len(md) > maxStoreBytes {
		panic("document is larger than " + itoa(maxStoreBytes) + " bytes")
	}
	r := pl.Lint(md, pl.DefaultOptions())

	kept := r.Issues
	if len(kept) > maxIssuesKept {
		kept = kept[:maxIssuesKept]
	}
	e := &entry{
		id:       nextID,
		by:       cur.Previous().Address(),
		height:   chainHeight(),
		bytes:    r.Bytes,
		lines:    r.Lines,
		errors:   r.Count(pl.Error),
		warnings: r.Count(pl.Warning),
		infos:    r.Count(pl.Info),
		issues:   kept,
	}
	entries.Set(key(e.id), e)
	nextID++
	total++
	for _, is := range r.Issues {
		n := 0
		if v := ruleHits.Get(is.Rule); v != nil {
			n = v.(int)
		}
		ruleHits.Set(is.Rule, n+1)
	}
	for entries.Size() > maxKept {
		k, _ := entries.GetByIndex(0)
		entries.Remove(k)
	}
	return "entry " + itoa(e.id) + "\n" + r.Summary() + "\n" + r.String()
}

func itoa(n int) string { return ufmt.Sprintf("%d", n) }

// ---- page ----

const usage = `## Use it

Read-only, no transaction and no fee:

` + "```" + `
gnokey query vm/qeval --data 'gno.land/r/g1c0p4dvudxzymk6txumejg5g06zzyj3wu29nky2/plumbline.Lint("# a\n### b")'
` + "```" + `

Keep a shareable result on this page:

` + "```" + `
gnokey maketx call -pkgpath gno.land/r/g1c0p4dvudxzymk6txumejg5g06zzyj3wu29nky2/plumbline -func Check -args '# a' ...
` + "```" + `

In your own realm tests:

` + "```go" + `
import pl "gno.land/p/g1c0p4dvudxzymk6txumejg5g06zzyj3wu29nky2/plumbline/v0"

func TestRender(t *testing.T) {
	pl.AssertClean(t, Render(""))
}
` + "```" + `
`

// Render serves the realm page. Paths: "" (home), "rules", "demo", "entry/<n>",
// and "selfcheck".
func Render(path string) string {
	switch {
	case path == "":
		return home()
	case path == "rules":
		return rulesPage()
	case path == "demo":
		return demoPage()
	case path == "selfcheck":
		return selfCheckPage()
	case strings.HasPrefix(path, "entry/"):
		return entryPage(strings.TrimPrefix(path, "entry/"))
	}
	return "# Not found\n\nNo page called " + sanitize.InlineCode(path) + ". Go back to the [home page](/r/g1c0p4dvudxzymk6txumejg5g06zzyj3wu29nky2/plumbline).\n"
}

func nav() string {
	return "[Home](/r/g1c0p4dvudxzymk6txumejg5g06zzyj3wu29nky2/plumbline) | [Rules](/r/g1c0p4dvudxzymk6txumejg5g06zzyj3wu29nky2/plumbline:rules) | [Demo](/r/g1c0p4dvudxzymk6txumejg5g06zzyj3wu29nky2/plumbline:demo) | [Self-check](/r/g1c0p4dvudxzymk6txumejg5g06zzyj3wu29nky2/plumbline:selfcheck)\n\n"
}

func home() string {
	var b strings.Builder
	b.WriteString("# Plumbline\n\n")
	b.WriteString(nav())
	b.WriteString("Plumbline checks the markdown a realm returns from `Render`. It finds the quiet mistakes: tables that do not draw, links that go nowhere, code fences that swallow the page, and the old column separator that no longer works.\n\n")
	b.WriteString("Built by Berry Creative LLC. Package: `gno.land/p/g1c0p4dvudxzymk6txumejg5g06zzyj3wu29nky2/plumbline/v0`.\n\n")
	b.WriteString("## Activity\n\n")
	b.WriteString(ufmt.Sprintf("Checks recorded: **%d**. Rules in force: **%d**.\n\n", total, len(pl.Rules())))
	if total > 0 {
		b.WriteString("Most common findings:\n\n| Rule | Times |\n|---|---|\n")
		ruleHits.Iterate("", "", func(k string, v any) bool {
			b.WriteString(ufmt.Sprintf("| %s | %d |\n", k, v.(int)))
			return false
		})
		b.WriteString("\n## Recent checks\n\n| # | Block | Caller | Lines | Errors | Warnings | Info |\n|---|---|---|---|---|---|---|\n")
		entries.ReverseIterate("", "", func(k string, v any) bool {
			e := v.(*entry)
			b.WriteString(ufmt.Sprintf("| [%d](/r/g1c0p4dvudxzymk6txumejg5g06zzyj3wu29nky2/plumbline:entry/%d) | %d | `%s` | %d | %d | %d | %d |\n",
				e.id, e.id, e.height, e.by.String(), e.lines, e.errors, e.warnings, e.infos))
			return false
		})
		b.WriteString("\n")
	}
	b.WriteString(usage)
	return b.String()
}

func rulesPage() string {
	var b strings.Builder
	b.WriteString("# Rules\n\n")
	b.WriteString(nav())
	b.WriteString("| ID | Highest severity | Check | Why |\n|---|---|---|---|\n")
	for _, r := range pl.Rules() {
		b.WriteString("| " + r.ID + " | " + r.Severity.String() + " | " + sanitize.TableCell(r.Title) + " | " + sanitize.TableCell(r.Why) + " |\n")
	}
	return b.String()
}

// demoSample is a page with deliberate mistakes.
const demoSample = "# Shop\n\n### Prices\n\n| Item | Price |\n|---|---|---|\n| tea | 3 |\n\n[docs](/r/Team/Docs) and [home]()\n\n```go\nfunc f() {}\n"

func demoPage() string {
	r := pl.Lint(demoSample, pl.DefaultOptions())
	var b strings.Builder
	b.WriteString("# Demo\n\n")
	b.WriteString(nav())
	b.WriteString("A small page with deliberate mistakes:\n\n")
	b.WriteString(sanitize.CodeBlock(demoSample))
	b.WriteString("\nWhat Plumbline reports (" + r.Summary() + "):\n\n")
	b.WriteString(r.Markdown())
	return b.String()
}

func selfCheckPage() string {
	var b strings.Builder
	b.WriteString("# Self-check\n\n")
	b.WriteString(nav())
	b.WriteString("Every page of this realm is run through Plumbline each time this page loads.\n\n| Page | Result |\n|---|---|\n")
	for _, p := range []string{"", "rules", "demo", "missing"} {
		var md string
		switch p {
		case "":
			md = home()
		case "rules":
			md = rulesPage()
		case "demo":
			md = demoPage()
		default:
			md = Render(p)
		}
		name := "home"
		if p != "" {
			name = p
		}
		r := pl.Lint(md, pl.DefaultOptions())
		verdict := r.Summary()
		if p == "demo" {
			verdict += " (the demo quotes a broken sample inside a code block, so it stays clean)"
		}
		b.WriteString("| " + name + " | " + verdict + " |\n")
	}
	return b.String()
}

func entryPage(s string) string {
	id := 0
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' || i > 8 {
			return "# Not found\n\nEntries are numbered. Go back to the [home page](/r/g1c0p4dvudxzymk6txumejg5g06zzyj3wu29nky2/plumbline).\n"
		}
		id = id*10 + int(s[i]-'0')
	}
	v := entries.Get(key(id))
	if v == nil {
		return "# Not found\n\nEntry " + itoa(id) + " is not on the page. Only the " + itoa(maxKept) + " most recent checks are kept.\n"
	}
	e := v.(*entry)
	var b strings.Builder
	b.WriteString("# Check " + itoa(e.id) + "\n\n" + nav())
	b.WriteString(ufmt.Sprintf("Block %d, caller `%s`. %d lines, %d bytes: %d errors, %d warnings, %d info.\n\n", e.height, e.by.String(), e.lines, e.bytes, e.errors, e.warnings, e.infos))
	b.WriteString(pl.Report{Issues: e.issues}.Markdown())
	if e.errors+e.warnings+e.infos > len(e.issues) {
		b.WriteString("\nOnly the first " + itoa(len(e.issues)) + " findings are kept.\n")
	}
	return b.String()
}
