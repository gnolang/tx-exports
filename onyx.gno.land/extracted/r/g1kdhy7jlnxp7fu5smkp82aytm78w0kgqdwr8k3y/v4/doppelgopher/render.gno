package doppelgopher

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	issueURL  = "https://github.com/gnolang/gno/issues/"
	pageLimit = 100
	repoURL   = "https://github.com/Aureliolo/doppelgopher"
	commitURL = "https://github.com/gnolang/gno/commit/"

	// listPerPage is the page size of every list. Programs and examples are shown whole.
	listPerPage = 25

	// A code box on a 390 px phone holds about 32 characters, an example sits two to a row on a desktop, and a program has the whole width.
	exampleWrap = 30
	programWrap = 76
)

// baseURL is this realm's own gnoweb path, set at deploy so links hold wherever it lands.
var baseURL string

var modes = []string{ModeLang, ModePersist}

// Render serves gnoweb. Views: "" or overview/<mode>, forecast[/page] or forecast/<ref>[/page] or forecast/<ref>/owner/<namespace>, releases[/page], differences[/page], about.
// Details: release/<ref>[/page], bucket/<id>[/example|/program|/chart|/releases[/page]], runner/<address>[/page].
func Render(path string) string {
	kind, arg, _ := strings.Cut(path, "/")
	switch {
	case path == "":
		return renderOverview(ModeLang)
	case kind == "overview":
		if arg == ModeLang || arg == ModePersist {
			return renderOverview(arg)
		}
	case path == "about":
		return renderAbout()
	case kind == "forecast":
		return renderForecastRoute(arg)
	case kind == "releases":
		if page, ok := pageNumber(arg); ok {
			return renderReleases(page)
		}
	case kind == "differences":
		if page, ok := pageNumber(arg); ok {
			return renderDifferences(page)
		}
	case kind == "release":
		ref, rest, _ := strings.Cut(arg, "/")
		if page, ok := pageNumber(rest); ok && validToken(ref, maxRef) {
			return renderRelease(ref, page)
		}
	case kind == "bucket":
		id, rest, _ := strings.Cut(arg, "/")
		tab, num, _ := strings.Cut(rest, "/")
		if page, ok := pageNumber(num); ok && validKebab(id) {
			return renderBucket(id, tab, page)
		}
	case kind == "runner":
		who, num, _ := strings.Cut(arg, "/")
		if page, ok := pageNumber(num); ok && address(who).IsValid() {
			return renderRunner(address(who), page)
		}
	}
	return notFound()
}

// missing is a not-found page that says what was not found without echoing the address, and links on.
func missing(what string) string {
	return nav("-") + "\n\n# Not found\n\n" + what + " Try the [Overview](" + baseURL + "), [Differences](" + baseURL + ":differences) or [Releases](" + baseURL + ":releases).\n"
}

func notFound() string { return missing("Nothing lives at this address.") }

var views = [][2]string{{"", "Overview"}, {"forecast", "Forecast"}, {"releases", "Releases"}, {"differences", "Differences"}, {"about", "About"}}

// nav is the first line of every page. The current view is plain text, every other view a link.
// Detail pages pass a path that is no view, so all views link.
func nav(current string) string {
	parts := make([]string, 0, len(views))
	for _, v := range views {
		switch {
		case v[0] == current:
			parts = append(parts, "**"+v[1]+"**")
		case v[0] == "":
			parts = append(parts, "["+v[1]+"]("+baseURL+")")
		default:
			parts = append(parts, "["+v[1]+"]("+baseURL+":"+v[0]+")")
		}
	}
	return strings.Join(parts, " | ")
}

const (
	logoURL    = "https://raw.githubusercontent.com/Aureliolo/doppelgopher/main/docs/assets/logo-128.png"
	logoCredit = "The gopher is derived from the Go gopher, designed by Renee French (CC BY 4.0). The gnome is an original illustration and is not an official Gno.land mark."
)

// Cell states of the overview grid.
const (
	cellNotRun = iota
	cellAbsent
	cellPresent
)

// listTitleMax is what a title may hold in a list row or the overview grid.
// Catalogue titles are written to fit it, with their verb in it.
const listTitleMax = 40

// overviewColumns is how many releases the overview grid shows. More squeeze the cells on a phone.
const overviewColumns = 2

func officialRun(mode, ref string) *Run {
	if official == "" {
		return nil
	}
	if v := latest.Get(latestKey(official, mode, ref)); v != nil {
		return v.(*Run)
	}
	return nil
}

func catalogueEntry(id string) *BucketInfo {
	if v := catalogue.Get(id); v != nil {
		return v.(*BucketInfo)
	}
	return nil
}

// listTitle is the one-line summary of a bucket for lists: its title cut at a word, or its id when it has none.
// Characters that would break a link or a table cell are dropped.
func listTitle(id string, info *BucketInfo, limit int) string {
	if info == nil || info.Title == "" {
		return id
	}
	t := []rune(strings.NewReplacer("[", " ", "]", " ", "|", " ", "`", " ").Replace(info.Title))
	if len(t) <= limit {
		return string(t)
	}
	cut := limit
	for i := limit; i > limit/2; i-- {
		if t[i] == ' ' {
			cut = i
			break
		}
	}
	return strings.TrimSpace(string(t[:cut])) + "..."
}

func issueLink(issue int) string {
	n := strconv.Itoa(issue)
	return "[#" + n + "](" + issueURL + n + ")"
}

func commitLink(commit string) string {
	return "[" + commit[:8] + "](" + commitURL + commit + ")"
}

func plural(n int, one string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + one + "s"
}

func when(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04") + " UTC"
}

// refRank orders releases: tagged versions by number, then every other ref (master) in first-seen order.
func refRank(ref string) (n [3]int, ok bool) {
	if len(ref) < 2 || ref[0] != 'v' {
		return n, false
	}
	parts := strings.Split(ref[1:], ".")
	if len(parts) < 3 {
		return n, false
	}
	for i := 0; i < 3; i++ {
		digits := 0
		for digits < len(parts[i]) && parts[i][digits] >= '0' && parts[i][digits] <= '9' {
			digits++
		}
		if digits == 0 {
			return n, false
		}
		v, err := strconv.Atoi(parts[i][:digits])
		if err != nil {
			return n, false
		}
		n[i] = v
	}
	return n, true
}

func refBefore(a, b string) bool {
	na, oka := refRank(a)
	nb, okb := refRank(b)
	if oka != okb {
		return oka
	}
	if !oka {
		return false
	}
	for i := 0; i < 3; i++ {
		if na[i] != nb[i] {
			return na[i] < nb[i]
		}
	}
	return a < b
}

// orderedRefs lists the releases with an official run, oldest first and master last.
// Every page and chart uses it, so the order is the same everywhere.
func orderedRefs() []string {
	var out []string
	refOrder.Iterate("", "", func(_ string, v any) bool {
		ref := v.(string)
		at := len(out)
		out = append(out, ref)
		for at > 0 && refBefore(ref, out[at-1]) {
			out[at], out[at-1] = out[at-1], out[at]
			at--
		}
		return false
	})
	return out
}

// earlierRun is the newest official run of a check among refs and its ref, or nil.
func earlierRun(mode string, refs []string) (string, *Run) {
	for i := len(refs) - 1; i >= 0; i-- {
		if run := officialRun(mode, refs[i]); run != nil {
			return refs[i], run
		}
	}
	return "", nil
}

// sinceEarlier says in words how a run differs from the earlier run of the same check.
func sinceEarlier(run *Run, prevRef string, prev *Run) string {
	if prev == nil {
		return "first release checked"
	}
	fresh, gone := missingFrom(run, prev), missingFrom(prev, run)
	if fresh == 0 && gone == 0 {
		return "no change since " + prevRef
	}
	var parts []string
	if fresh > 0 {
		parts = append(parts, strconv.Itoa(fresh)+" new")
	}
	if gone > 0 {
		parts = append(parts, strconv.Itoa(gone)+" gone")
	}
	return strings.Join(parts, ", ") + " since " + prevRef
}

// missingFrom counts the buckets of a that b lacks.
func missingFrom(a, b *Run) (n int) {
	a.Buckets.Iterate("", "", func(id string, _ any) bool {
		if !b.Buckets.Has(id) {
			n++
		}
		return false
	})
	return n
}

// bucketMode is the one check whose official runs contain the bucket, or "" when none or both do.
func bucketMode(id string) string {
	found := ""
	for _, mode := range modes {
		for _, ref := range orderedRefs() {
			if run := officialRun(mode, ref); run != nil && run.Buckets.Has(id) {
				if found != "" {
					return ""
				}
				found = mode
				break
			}
		}
	}
	return found
}

// latestShownMode is the check that shows the bucket on the newest release that shows it in either check, or "" when none does.
func latestShownMode(id string) string {
	refs := orderedRefs()
	for i := len(refs) - 1; i >= 0; i-- {
		for _, mode := range modes {
			if run := officialRun(mode, refs[i]); run != nil && run.Buckets.Has(id) {
				return mode
			}
		}
	}
	return ""
}

// exampleMode is the check that made an example: the one that shows the bucket on its release, else the one that showed it last.
func exampleMode(id, ref string) string {
	found := ""
	for _, mode := range modes {
		if run := officialRun(mode, ref); run != nil && run.Buckets.Has(id) {
			if found != "" {
				return latestShownMode(id)
			}
			found = mode
		}
	}
	if found != "" {
		return found
	}
	return latestShownMode(id)
}

// bucketTabs is the second line of a bucket page, in the style of nav. An entry without an example or program has no such tab.
func bucketTabs(id string, info *BucketInfo, current string) string {
	hasExample := info != nil && (info.Left != "" || info.Right != "")
	hasProgram := info != nil && info.Program != ""
	tabs := [][2]string{{"", "Summary"}, {"example", "Example"}, {"program", "Program"}, {"chart", "Chart"}, {"releases", "Releases"}}
	var parts []string
	for _, t := range tabs {
		switch {
		case t[0] == "example" && !hasExample, t[0] == "program" && !hasProgram:
		case t[0] == current:
			parts = append(parts, "**"+t[1]+"**")
		case t[0] == "":
			parts = append(parts, "["+t[1]+"]("+baseURL+":bucket/"+id+")")
		default:
			parts = append(parts, "["+t[1]+"]("+baseURL+":bucket/"+id+"/"+t[0]+")")
		}
	}
	return strings.Join(parts, " | ")
}

// bucketSeries reads official runs only, oldest release first and master last,
// for every release that has an official run. cases is how many cases the bucket's check ran there, -1 when it did not run.
func bucketSeries(id string) (labels []string, counts, cases []int) {
	mode := bucketMode(id)
	for _, ref := range orderedRefs() {
		seen, total, ran := false, 0, -1
		for _, m := range modes {
			run := officialRun(m, ref)
			if run == nil {
				continue
			}
			seen = true
			if c := run.Buckets.Get(id); c != nil {
				total += c.(int)
			}
			if mode == "" || m == mode {
				if ran < 0 {
					ran = 0
				}
				ran += run.Cases
			}
		}
		if seen {
			labels = append(labels, ref)
			counts = append(counts, total)
			cases = append(cases, ran)
		}
	}
	return labels, counts, cases
}

func anyPositive(counts []int) bool {
	for _, c := range counts {
		if c > 0 {
			return true
		}
	}
	return false
}

// codeBlock fences s with more backticks than any run inside it.
func codeBlock(s string) string {
	longest, run := 0, 0
	for i := 0; i < len(s); i++ {
		if s[i] == '`' {
			run++
			if run > longest {
				longest = run
			}
		} else {
			run = 0
		}
	}
	n := 3
	if longest >= n {
		n = longest + 1
	}
	fence := strings.Repeat("`", n)
	return fence + "\n" + s + "\n" + fence + "\n"
}

func releaseLink(ref string) string {
	return "[" + ref + "](" + baseURL + ":release/" + ref + ")"
}

// subjectOf names what a check runs, for the headline.
func subjectOf(mode string) string {
	if mode == ModeLang {
		return "Go code"
	}
	return "Realm code"
}

// newestRelease is the newest tagged release with an official run, or "".
func newestRelease(refs []string) string {
	for i := len(refs) - 1; i >= 0; i-- {
		if _, ok := refRank(refs[i]); ok {
			return refs[i]
		}
	}
	return ""
}

func cellState(mode, ref, id string) int {
	run := officialRun(mode, ref)
	switch {
	case run == nil:
		return cellNotRun
	case run.Buckets.Has(id):
		return cellPresent
	}
	return cellAbsent
}

// changes is true when the bucket's state differs between two columns that ran.
func changes(states []int) bool {
	first := -1
	for _, st := range states {
		if st == cellNotRun {
			continue
		}
		if first >= 0 && st != first {
			return true
		}
		first = st
	}
	return false
}

func latestRunTime(refs []string) (last int64) {
	for _, ref := range refs {
		for _, m := range modes {
			if run := officialRun(m, ref); run != nil && run.Time > last {
				last = run.Time
			}
		}
	}
	return last
}

// verdictLabel is how a catalogue verdict reads on a page.
func verdictLabel(info *BucketInfo) string {
	switch {
	case info == nil:
		return "uncatalogued"
	case info.Found:
		return "found by Doppelgopher"
	}
	if info.Verdict == VerdictNew {
		return "unreported"
	}
	return info.Verdict
}

// listVerdict is the verdict as a list row shows it. "found" is the word the legend gives it, and it leaves room for a long title.
func listVerdict(info *BucketInfo) string {
	if info != nil && info.Found {
		return "found"
	}
	return verdictLabel(info)
}

// pageNumber reads the optional page after a view path. Page 1 may be omitted.
func pageNumber(arg string) (int, bool) {
	if arg == "" {
		return 1, true
	}
	n, err := strconv.Atoi(arg)
	return n, err == nil && n >= 1 && strconv.Itoa(n) == arg
}

// pageCount is how many pages hold total items, at least one.
func pageCount(total, per int) int {
	if total <= per {
		return 1
	}
	return (total + per - 1) / per
}

// pager links the neighbouring pages of a view. before and after name the links to the lower and higher page.
func pager(view string, page, pages int, before, after string) string {
	if pages <= 1 {
		return ""
	}
	out := "Page " + strconv.Itoa(page) + " of " + strconv.Itoa(pages) + "."
	if page > 1 {
		out += " [" + before + "](" + baseURL + ":" + view + "/" + strconv.Itoa(page-1) + ")"
	}
	if page < pages {
		out += " [" + after + "](" + baseURL + ":" + view + "/" + strconv.Itoa(page+1) + ")"
	}
	return out + "\n"
}

// bucketLines is one line per bucket of the official runs of a release, with its check named.
// A non-empty only limits it to that check.
func bucketLines(ref, only string) []string {
	var out []string
	for _, mode := range modes {
		if only != "" && mode != only {
			continue
		}
		run := officialRun(mode, ref)
		if run == nil {
			continue
		}
		run.Buckets.Iterate("", "", func(id string, count any) bool {
			info := catalogueEntry(id)
			line := "- [" + listTitle(id, info, listTitleMax) + "](" + baseURL + ":bucket/" + id + ") (" + mode + "): " + strconv.Itoa(count.(int)) + " of " + plural(run.Cases, "case") + ", " + listVerdict(info)
			if info != nil && info.Issue > 0 {
				line += ", " + issueLink(info.Issue)
			}
			out = append(out, line+".")
			return false
		})
	}
	return out
}

// verdictNote points at the one place the verdict words are explained.
func verdictNote() string {
	return "Verdicts: [what the words mean](" + baseURL + ":about#verdicts)."
}

const aboutTop = "Doppelgopher tells you which Gno release breaks your realm, and where the GnoVM differs from Go. Source and method: [github.com/Aureliolo/doppelgopher](" + repoURL + ").\n\n" +
	"## What it checks\n\n"

const about = "- **lang** runs random programs under Go and Gno. Any difference in output, panic or exit counts.\n" +
	"- **persist** runs random realms three ways: as one transaction, as one transaction per operation, and as one crossing call, which is one call into another realm. Any difference counts.\n\n" +
	"## Verdicts\n\n" +
	"A **difference** (the tool calls it a bucket) groups differing cases by one cause.\n\n" +
	"- **unreported**: on no list, so nobody has filed it. A list shows this word only while such a difference exists.\n" +
	"- **found**: Doppelgopher found it and the issue was filed from its findings.\n" +
	"- **known**: someone else filed the issue.\n" +
	"- **intended**: Gno documents the difference, so it is not a bug.\n" +
	"- **uncatalogued**: the board has no title or verdict for it yet.\n\n" +
	"## Reading the pages\n\n" +
	"Only the official runner's runs count on the Overview, Releases and Differences pages. Runs from anyone else show under their own address.\n\n" +
	"The lang check depends on the Go version it ran with, shown on each release page. Releases checked with different Go versions are not strictly comparable.\n"

func aboutForecast() string {
	out := "- **forecast** deploys every realm it is given on a Gno release, runs its tests there, and lists those that are refused or fail."
	if refs := forecastRefs(); len(refs) > 0 {
		return out + " Stored for " + strings.Join(refs, ", ") + ".\n"
	}
	return out + " None is stored yet.\n"
}

func renderAbout() string {
	var b strings.Builder
	b.WriteString(nav("about") + "\n\n# About\n\n" + aboutTop + aboutForecast() + about)
	if official != "" {
		b.WriteString("\n## Who submits\n\nThe official runner is this address:\n\n[`" + official.String() + "`](" + baseURL + ":runner/" + official.String() + ")\n\n")
		if last := latestRunTime(orderedRefs()); last > 0 {
			b.WriteString("Its latest run on this board is from " + when(last) + ".\n")
		}
	}
	b.WriteString("\n## Credits\n\n" + logoCredit + "\n")
	return b.String()
}

func noOfficial(view string) string {
	return nav(view) + "\n\nNo official runner is set yet.\n"
}

// overviewTabs switches the overview between the two checks and says what each compares.
func overviewTabs(mode string) string {
	parts := make([]string, len(modes))
	for i, m := range modes {
		if m == mode {
			parts[i] = "**" + m + "**"
		} else {
			parts[i] = "[" + m + "](" + baseURL + ":overview/" + m + ")"
		}
	}
	return strings.Join(parts, " | ") + "\n\nlang: the same code in Go and in Gno. persist: one transaction against many."
}

// headline asks whether master (the newest ref) and the newest release show the same differences, and answers.
func headline(mode string, refs []string) string {
	subject := subjectOf(mode)
	newest, release := refs[len(refs)-1], newestRelease(refs)
	run := officialRun(mode, newest)
	if run == nil {
		return "No official " + mode + " run on " + newest + " yet."
	}
	other := officialRun(mode, release)
	if release == "" || release == newest || other == nil {
		return subject + " shows " + plural(run.Buckets.Size(), "difference") + " on " + newest + "."
	}
	both := 0
	run.Buckets.Iterate("", "", func(id string, _ any) bool {
		if other.Buckets.Has(id) {
			both++
		}
		return false
	})
	pair := newest + " and " + release
	ask := "Do " + pair + " show the same differences? "
	switch {
	case both != run.Buckets.Size() || both != other.Buckets.Size():
		return ask + "No: " + strconv.Itoa(run.Buckets.Size()) + " vs " + strconv.Itoa(other.Buckets.Size()) + ", " + strconv.Itoa(both) + " shared."
	case both == 0:
		return ask + "Yes: none on either."
	}
	return ask + "Yes: " + strconv.Itoa(both) + " on both."
}

var cellText = [...]string{"-", "no", "yes"}

// overviewTable has one list line per bucket seen in the shown columns, columns oldest first, since a table
// does not fit a phone. Lines whose state changes between columns come first, then the rest, newest column first.
// total is how many buckets the columns hold.
func overviewTable(mode string, cols []string) (table string, total int) {
	var ids []string
	seen := map[string]bool{}
	for i := len(cols) - 1; i >= 0; i-- {
		if run := officialRun(mode, cols[i]); run != nil {
			run.Buckets.Iterate("", "", func(id string, _ any) bool {
				if !seen[id] {
					seen[id] = true
					ids = append(ids, id)
				}
				return false
			})
		}
	}
	if len(ids) == 0 {
		return "No differences found.\n", 0
	}
	rows := make([][]int, len(ids))
	var moving, steady []int
	for n, id := range ids {
		for _, ref := range cols {
			rows[n] = append(rows[n], cellState(mode, ref, id))
		}
		if changes(rows[n]) {
			moving = append(moving, n)
		} else {
			steady = append(steady, n)
		}
	}
	var b strings.Builder
	for shown, n := range append(moving, steady...) {
		if shown == listPerPage {
			break
		}
		b.WriteString("- [" + listTitle(ids[n], catalogueEntry(ids[n]), listTitleMax) + "](" + baseURL + ":bucket/" + ids[n] + "): ")
		prev := cellNotRun
		for c, st := range rows[n] {
			text := cellText[st]
			if st != cellNotRun && prev != cellNotRun && st != prev {
				text = "**" + text + "**"
			}
			if st != cellNotRun {
				prev = st
			}
			if c > 0 {
				b.WriteString(", ")
			}
			b.WriteString(cols[c] + " " + text)
		}
		b.WriteString("\n")
	}
	return b.String(), len(ids)
}

const (
	intro = "Doppelgopher tells you which Gno release breaks your realm. It deploys your realm on the Gno releases you pick, runs its tests there, " +
		"and names the first release that breaks it. It also diffs the GnoVM against Go, to find bugs in Gno itself."
	bugsText = "[#6612](" + issueURL + "6612), [#6613](" + issueURL + "6613), [#6614](" + issueURL + "6614) and a new trigger for [#5694](" + issueURL + "5694#issuecomment-7636894117)."
)

// statColumns is the row of headline numbers. Gnoweb stacks the columns on a narrow screen.
func statColumns(newest string, diffs, persist int) string {
	var first string
	if fc := headlineForecast(); fc != nil {
		first = "**" + strconv.Itoa(fc.Broken) + " of " + strconv.Itoa(fc.Total) + "**\n\nmainnet realms break on " + fc.Ref + ". [See which](" + baseURL + ":forecast)"
	} else {
		first = "**No forecast yet**\n\nIt will say how many mainnet realms break on the release mainnet runs and on master, the next release. [Forecast](" + baseURL + ":forecast)"
	}
	second := "**3 Gno bugs filed**\n\n" + bugsText
	third := "**" + plural(diffs, "difference") + "**\n\nbetween Go and Gno on " + newest + ". [See them](" + baseURL + ":differences)"
	if persist > 0 {
		third += "\n\nAlso " + plural(persist, "persist difference") + ", where one transaction and many disagree."
	}
	return "<gno-columns>\n" + first + "\n<gno-columns-sep />\n" + second + "\n<gno-columns-sep />\n" + third + "\n</gno-columns>\n\n"
}

func forecastAlert() string {
	fc := headlineForecast()
	if fc == nil {
		return ""
	}
	return "> [!WARNING] " + fc.headline() + "\n> The forecast groups the breaks by root cause, and says whether each also fails our sandbox check on " + mainnetRef + ", the release mainnet runs. [Open the forecast](" + baseURL + ":forecast).\n\n"
}

func renderOverview(mode string) string {
	if official == "" {
		return nav("") + "\n\n# Doppelgopher\n\nNo official runner is set yet.\n"
	}
	refs := orderedRefs()
	if len(refs) == 0 {
		return nav("") + "\n\n# Doppelgopher\n\nNo official run yet.\n"
	}
	newest := refs[len(refs)-1]
	diffs, persist := len(bucketLines(newest, ModeLang)), len(bucketLines(newest, ModePersist))
	cols := refs
	if len(cols) > overviewColumns {
		cols = cols[len(cols)-overviewColumns:]
	}
	table, total := overviewTable(mode, cols)
	var b strings.Builder
	b.WriteString(nav("") + "\n\n# Doppelgopher\n\n![Doppelgopher logo, a gopher in a gnome hat](" + logoURL + ")\n\n" + intro + "\n\n" + forecastAlert() + statColumns(newest, diffs, persist))
	b.WriteString("## Use it on your realm\n\nClone [the repo](" + repoURL + "), build it with `go build -o doppelgopher ./cmd/doppelgopher` and run `./doppelgopher releases -pkg ../myrealm`. It prints the first Gno ref that breaks your realm.\n\n")
	b.WriteString("## Where to look\n\n" +
		"- [Forecast](" + baseURL + ":forecast): which mainnet realms break on the release mainnet runs and on master, the next release\n" +
		"- [Releases](" + baseURL + ":releases): the checks on each Gno release\n" +
		"- [Differences](" + baseURL + ":differences): what the checks found on " + newest + "\n" +
		"- [About](" + baseURL + ":about): what the checks and verdicts mean\n" +
		"- [Source](" + repoURL + "): the code and the method\n\n")
	b.WriteString("## Differences by release\n\n" + headline(mode, refs) + "\n\n" + overviewTabs(mode) + "\n\n" + table)
	if total > listPerPage {
		b.WriteString("\nShowing " + strconv.Itoa(listPerPage) + " of " + strconv.Itoa(total) + ", changes first. [All differences](" + baseURL + ":differences)\n")
	} else if total > 0 {
		b.WriteString("\n[All differences](" + baseURL + ":differences). " + verdictNote() + "\n")
	}
	return b.String()
}

func renderReleases(page int) string {
	if official == "" {
		return noOfficial("releases")
	}
	refs := orderedRefs()
	pages := pageCount(len(refs), listPerPage)
	if page > pages {
		return notFound()
	}
	end := len(refs) - (page-1)*listPerPage
	start := end - listPerPage
	if start < 0 {
		start = 0
	}
	var b strings.Builder
	b.WriteString(nav("releases") + "\n\n# Releases\n\nThe latest official run of each check, newest release first.\n\n## Runs\n\n")
	for i := end - 1; i >= start; i-- {
		var parts []string
		for _, mode := range modes {
			if run := officialRun(mode, refs[i]); run != nil {
				prevRef, prev := earlierRun(mode, refs[:i])
				parts = append(parts, mode+" "+plural(run.Buckets.Size(), "difference")+" ("+sinceEarlier(run, prevRef, prev)+")")
			}
		}
		if fc := forecastOf(refs[i]); fc != nil {
			parts = append(parts, "forecast "+strconv.Itoa(fc.Broken)+" of "+strconv.Itoa(fc.Total)+" realms break")
		}
		b.WriteString("- " + releaseLink(refs[i]) + ": " + strings.Join(parts, ", ") + "\n")
	}
	b.WriteString("\n## How to read the counts\n\nThe brackets compare a check with its run on the ref before. New means the difference appeared there. Gone means it is no longer shown.\n\n" + pager("releases", page, pages, "Newer", "Older"))
	return b.String()
}

func renderDifferences(page int) string {
	if official == "" {
		return noOfficial("differences")
	}
	refs := orderedRefs()
	var lines []string
	newest := ""
	if len(refs) > 0 {
		newest = refs[len(refs)-1]
		lines = bucketLines(newest, "")
	}
	pages := pageCount(len(lines), listPerPage)
	if page > pages {
		return notFound()
	}
	var b strings.Builder
	b.WriteString(nav("differences") + "\n\n# Differences")
	if newest != "" {
		b.WriteString(" on " + newest)
	}
	b.WriteString("\n\n")
	if len(lines) == 0 {
		b.WriteString("No differences found.\n")
		return b.String()
	}
	end := page * listPerPage
	if end > len(lines) {
		end = len(lines)
	}
	b.WriteString("## Found\n\n" + strings.Join(lines[(page-1)*listPerPage:end], "\n") + "\n\n" + verdictNote() + "\n\n" + pager("differences", page, pages, "Previous", "Next"))
	return b.String()
}

// goNote warns when a release's lang run used another Go version than the newest release's, since that can change lang buckets.
func goNote(ref string) string {
	run := officialRun(ModeLang, ref)
	refs := orderedRefs()
	if run == nil || len(refs) == 0 {
		return ""
	}
	newest := officialRun(ModeLang, refs[len(refs)-1])
	if newest == nil || newest.GoVersion == run.GoVersion || run.GoVersion == "" {
		return ""
	}
	return "This lang run used " + run.GoVersion + ", the newest used " + newest.GoVersion + ". A Go version can change lang differences, so compare with care.\n\n"
}

func renderRelease(ref string, page int) string {
	var facts []string
	for _, mode := range modes {
		if run := officialRun(mode, ref); run != nil {
			f := "- " + mode + ": commit " + commitLink(run.GnoCommit) + ", " + plural(run.Cases, "case")
			if run.GoVersion != "" {
				f += ", " + run.GoVersion
			}
			facts = append(facts, f)
		}
	}
	fc := forecastOf(ref)
	if len(facts) == 0 && fc == nil {
		return missing("No official run exists for that release.")
	}
	lines := bucketLines(ref, "")
	pages := pageCount(len(lines), listPerPage)
	if page > pages {
		return notFound()
	}
	name := "Gno " + ref
	if _, tagged := refRank(ref); tagged {
		name = "Gno release " + ref
	}
	var b strings.Builder
	b.WriteString(nav("release") + "\n\n# " + name + "\n\n")
	if fc != nil {
		facts = append(facts, "- forecast: "+fc.headline()+". [See which]("+baseURL+":forecast)")
	}
	b.WriteString(strings.Join(facts, "\n") + "\n\n" + goNote(ref))
	if len(lines) == 0 {
		b.WriteString("No differences found.\n")
		return b.String()
	}
	b.WriteString("## Differences\n\n" + strings.Join(lines[(page-1)*listPerPage:minInt(page*listPerPage, len(lines))], "\n") + "\n\n")
	b.WriteString(verdictNote() + "\n\n" + pager("release/"+ref, page, pages, "Previous", "Next"))
	return b.String()
}

// sides names the two results of an example for a check.
func sides(mode string) (left, right string) {
	switch mode {
	case ModeLang:
		return "Go", "Gno"
	case ModePersist:
		return "Left", "Right"
	}
	return "Left", "Right"
}

// legend says what the two sides of an example are for the check a bucket was seen in.
func legend(mode string) string {
	switch mode {
	case ModeLang:
		return "Go is what Go printed. Gno is what Gno printed."
	case ModePersist:
		return "Both sides run the same operations. Left is the whole list as one transaction or one crossing call. Right is one transaction per operation. " +
			"If an operation fails on its own, Left says it was not run and Right holds the error."
	}
	return "The two sides are the two results being compared: Go and Gno for lang, one transaction and one per operation for persist."
}

// atNote explains the marker lines of a lang example.
const atNote = "A line such as `@name:` marks one check in the program and names it. The lines under it are what that side printed for it."

// programText splits off the leading comment that says what the stored program leaves out, so a page can say it in a sentence.
func programText(p string) (code, note string) {
	lines := splitLines(p)
	if !strings.HasPrefix(lines[0], "// Imports") {
		return p, ""
	}
	rest := lines[1:]
	if len(rest) > 0 && strings.TrimSpace(rest[0]) == "" {
		rest = rest[1:]
	}
	return strings.Join(rest, "\n"), escapeMarkdown(strings.TrimPrefix(lines[0], "// "))
}

func verdictMeaning(info *BucketInfo) string {
	switch {
	case info == nil:
		return "It has no catalogue entry yet."
	case info.Found:
		return "Doppelgopher found it, and the issue was filed from its findings."
	}
	switch info.Verdict {
	case VerdictNew:
		return "No list holds it, so nobody has filed it."
	case VerdictKnown:
		return "Someone else filed the issue."
	}
	return "Gno documents the difference, so it is not a bug."
}

func renderBucket(id, tab string, page int) string {
	info := catalogueEntry(id)
	labels, counts, cases := bucketSeries(id)
	if info == nil && !anyPositive(counts) {
		return missing("No difference has that name.")
	}
	title := id
	if info != nil && info.Title != "" {
		title = listTitle(id, info, maxTitle)
	}
	head := nav("bucket") + "\n\n# " + title + "\n\n" + bucketTabs(id, info, tab) + "\n\n"
	switch tab {
	case "":
		if page == 1 {
			return head + bucketSummary(id, info, labels, counts, cases)
		}
	case "example":
		if info != nil && (info.Left != "" || info.Right != "") && page == 1 {
			return renderExample(id, info, head)
		}
	case "program":
		if info != nil && info.Program != "" && page == 1 {
			code, note := programText(info.Program)
			if note != "" {
				note += "\n\n"
			}
			return head + "## Program\n\n" + note + codeBlock(numbered(code, programWrap))
		}
	case "chart":
		if page == 1 {
			var ranLabels []string
			var ranCounts []int
			for i, c := range cases {
				if c >= 0 {
					ranLabels, ranCounts = append(ranLabels, labels[i]), append(ranCounts, counts[i])
				}
			}
			if len(ranLabels) > chartMax {
				ranLabels, ranCounts = ranLabels[len(ranLabels)-chartMax:], ranCounts[len(ranCounts)-chartMax:]
			}
			return head + "## Chart\n\n" + chartImage(id, ranLabels, ranCounts) + "\n\nA filled dot means the difference is present on that release, a ring means it is absent. Releases that did not run the check are left out.\n"
		}
	case "releases":
		return renderBucketReleases(id, head, labels, counts, cases, page)
	}
	return notFound()
}

func bucketSummary(id string, info *BucketInfo, labels []string, counts, cases []int) string {
	var b strings.Builder
	b.WriteString("## Summary\n\n")
	if info == nil {
		b.WriteString("**" + id + "** has no catalogue entry yet.\n\n")
	} else {
		b.WriteString("**Verdict:** " + verdictLabel(info))
		if info.Issue > 0 {
			b.WriteString(", " + issueLink(info.Issue))
		}
		b.WriteString(". " + verdictMeaning(info) + " " + verdictNote() + "\n\n")
	}
	present, first, last := 0, -1, -1
	for i, c := range counts {
		if c > 0 {
			present++
			if first < 0 {
				first = i
			}
			last = i
		}
	}
	if present > 0 {
		b.WriteString("- Seen on " + strconv.Itoa(present) + " of " + plural(len(labels), "release") + ", first on " + releaseLink(labels[first]) + ".\n")
		b.WriteString("- Newest sighting: " + releaseLink(labels[last]) + ", " + strconv.Itoa(counts[last]) + " of " + plural(cases[last], "case") + ".\n")
	}
	if mode := bucketMode(id); mode != "" {
		b.WriteString("- Check: " + mode + ". " + legend(mode) + "\n")
	}
	b.WriteString("- Id: `" + id + "`\n")
	return b.String()
}

// numbered is the text with a line number in front of every row. A continuation row shows ".." for its number,
// so a long line is never cut without a sign.
func numbered(s string, width int) string {
	lines := splitLines(s)
	w := numWidth(len(lines))
	var rows []string
	for i, l := range lines {
		for j, p := range strings.Split(wrap(l, width-w-3), "\n") {
			n := strconv.Itoa(i + 1)
			if j > 0 {
				n = ".."
			}
			rows = append(rows, strings.Repeat(" ", w-len(n))+n+" | "+p)
		}
	}
	return strings.Join(rows, "\n")
}

func splitLines(s string) []string { return strings.Split(s, "\n") }

// numWidth is how many columns line numbers up to n take, at least two so ".." fits.
func numWidth(n int) int {
	if w := len(strconv.Itoa(n)); w > 2 {
		return w
	}
	return 2
}

// firstDifference is the number of the first line the two sides do not share, or 0 when they are the same.
func firstDifference(left, right string) int {
	l, r := splitLines(left), splitLines(right)
	for i := 0; i < len(l) || i < len(r); i++ {
		if i >= len(l) || i >= len(r) || l[i] != r[i] {
			return i + 1
		}
	}
	return 0
}

func renderExample(id string, info *BucketInfo, head string) string {
	mode := exampleMode(id, info.Ref)
	l, r := sides(mode)
	label := "**Example**"
	if info.Ref != "" {
		label += " from " + releaseLink(info.Ref)
		if run := officialRun(mode, info.Ref); run != nil && !run.Buckets.Has(id) {
			label += " (the latest run there no longer shows it)"
		}
	}
	if line := firstDifference(info.Left, info.Right); line == 0 {
		label += ": the two sides are the same."
	} else {
		label += ": the two sides first differ at line " + strconv.Itoa(line) + "."
	}
	side := func(name, text string) string { return "**" + name + "**\n\n" + codeBlock(numbered(text, exampleWrap)) }
	note := ""
	if mode == ModeLang && (strings.HasPrefix(info.Left, "@") || strings.HasPrefix(info.Right, "@") || strings.Contains(info.Left+info.Right, "\n@")) {
		note = " " + atNote
	}
	return head + "## Example\n\n" + label + "\n\n" + legend(mode) + note + "\n\n<gno-columns>\n" + side(l, info.Left) + "<gno-columns-sep />\n" + side(r, info.Right) + "</gno-columns>\n"
}

func renderBucketReleases(id, head string, labels []string, counts, cases []int, page int) string {
	pages := pageCount(len(labels), listPerPage)
	if page > pages {
		return notFound()
	}
	end := len(labels) - (page-1)*listPerPage
	start := end - listPerPage
	if start < 0 {
		start = 0
	}
	var b strings.Builder
	b.WriteString(head + "## Releases\n\n")
	for i := end - 1; i >= start; i-- {
		state := strconv.Itoa(counts[i]) + " of " + plural(cases[i], "case")
		switch {
		case cases[i] < 0:
			state = "not run"
		case counts[i] == 0:
			state = "absent"
		}
		b.WriteString("- [" + labels[i] + "](" + baseURL + ":release/" + labels[i] + "): " + state + "\n")
	}
	return b.String() + "\n" + pager("bucket/"+id+"/releases", page, pages, "Newer", "Older")
}

// wrap breaks lines longer than width so an example is never cut off at the edge of its box. Tabs become four spaces, since a box shows a tab eight wide.
func wrap(s string, width int) string {
	var out []string
	for _, line := range strings.Split(strings.ReplaceAll(s, "\t", "    "), "\n") {
		runes := []rune(line)
		for len(runes) > width {
			n := width
			window := string(runes[:width])
			if cut := strings.LastIndex(window, " "); cut > 0 {
				n = len([]rune(window[:cut]))
			}
			out = append(out, string(runes[:n]))
			runes = []rune(strings.TrimLeft(string(runes[n:]), " "))
		}
		out = append(out, string(runes))
	}
	return strings.Join(out, "\n")
}

func renderRunner(addr address, page int) string {
	var b strings.Builder
	b.WriteString(nav("runner") + "\n\n# Runner\n\n`" + addr.String() + "`")
	if addr == official {
		b.WriteString(" is the official runner.")
	}
	b.WriteString("\n\n")
	v := byRunner.Get(addr.String())
	if v == nil {
		if page > 1 {
			return notFound()
		}
		b.WriteString("No runs from this address.\n")
		return b.String()
	}
	var lines []string
	v.(*avl.Tree).ReverseIterateByOffset(0, pageLimit, func(_ string, r any) bool {
		run := r.(*Run)
		ref := run.GnoRef
		if addr == official {
			ref = releaseLink(ref)
		}
		lines = append(lines, "- Run "+strconv.Itoa(run.ID)+", "+when(run.Time)+", "+run.Mode+" on "+ref+
			" ("+commitLink(run.GnoCommit)+
			"), "+plural(run.Cases, "case")+", "+plural(run.Buckets.Size(), "difference"))
		return false
	})
	pages := pageCount(len(lines), listPerPage)
	if page > pages {
		return notFound()
	}
	end := minInt(page*listPerPage, len(lines))
	b.WriteString(strings.Join(lines[(page-1)*listPerPage:end], "\n") + "\n\n")
	b.WriteString(pager("runner/"+addr.String(), page, pages, "Newer", "Older"))
	return b.String()
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}
