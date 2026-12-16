package doppelgopher

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	issueURL  = "https://github.com/gnolang/gno/issues/"
	pageLimit = 50
)

// baseURL is this realm's own gnoweb path, set at deploy so links hold wherever it lands.
var baseURL string

var modes = []string{ModeLang, ModePersist}

// Render serves gnoweb. Views: "" or overview/<mode>, releases[/page], differences[/page], about.
// Details: release/<ref>[/page], bucket/<id>[/example[/page]|/program[/page]|/chart|/releases[/page]], runner/<address>[/page].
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

func notFound() string {
	return nav("-") + "\n\n# Not found\n\nNothing lives at this address.\n"
}

var views = [][2]string{{"", "Overview"}, {"releases", "Releases"}, {"differences", "Differences"}, {"about", "About"}}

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

const (
	repoURL   = "https://github.com/Aureliolo/doppelgopher"
	commitURL = "https://github.com/gnolang/gno/commit/"
	wrapAt    = 67
)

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

// listTitleMax is what a title may hold in a list row or the overview grid.
// Catalogue titles are written to fit it, with their verb in it.
const listTitleMax = 40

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

// Page sizes are what fits under gnoweb's header and footer at 1280x720, measured with the fit check.
// A heading is set larger than the text, so it costs about two rows of list.
const (
	releasesPerPage       = 5
	differencesPerPage    = 4
	releaseBucketsPerPage = 2
	runnerRunsPerPage     = 5
	exampleRowsPerPage    = 4
	programRowsPerPage    = 4
	bucketReleasesPerPage = 5
	overviewRows          = 1
	overviewColumns       = 5
	diffContextRows       = 1
)

const verdictLegend = "unreported: on no list. found: our issue. known: others' issue. intended: Gno documents it."

const about = "A differential tester for the GnoVM. Source and method: [github.com/Aureliolo/doppelgopher](" + repoURL + ").\n\n" +
	"- **lang** runs random programs under Go and Gno. Any difference in output, panic or exit counts.\n" +
	"- **persist** runs random realms three ways: as one transaction, as one transaction per operation, and as one crossing call, which is one call into another realm. Any difference counts.\n\n"

const glossary = "A **difference** (the tool calls it a bucket) groups differing cases by one cause. It is **unreported** (on no list), **found** (we filed the issue), " +
	"**known** (others filed it) or **intended** (Gno documents it). Only the official runner's runs count"

func renderAbout() string {
	var b strings.Builder
	b.WriteString(nav("about") + "\n\n" + about + glossary)
	if official != "" {
		b.WriteString(": [" + official.String() + "](" + baseURL + ":runner/" + official.String() + ")")
		b.WriteString(". It submits a run every night")
		if last := latestRunTime(orderedRefs()); last > 0 {
			b.WriteString(", the latest on " + when(last))
		}
	}
	b.WriteString(".\n")
	return b.String()
}

func releaseLink(ref string) string {
	return "[" + ref + "](" + baseURL + ":release/" + ref + ")"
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
	return strings.Join(parts, " | ") + ". lang: same code in Go and Gno. persist: one transaction against many."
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

// headline asks whether master (the newest ref) and the newest release show the same differences, and answers.
func headline(mode string, refs []string) string {
	subject := subjectOf(mode)
	newest, release := refs[len(refs)-1], newestRelease(refs)
	run := officialRun(mode, newest)
	if run == nil {
		return "**Doppelgopher.** No official " + mode + " run on " + newest + " yet."
	}
	other := officialRun(mode, release)
	if release == "" || release == newest || other == nil {
		return "**Doppelgopher.** " + subject + " shows " + plural(run.Buckets.Size(), "difference") + " on " + newest + "."
	}
	both := 0
	run.Buckets.Iterate("", "", func(id string, _ any) bool {
		if other.Buckets.Has(id) {
			both++
		}
		return false
	})
	pair := newest + " and " + release
	ask := "**Doppelgopher.** Do " + pair + " show the same differences? "
	switch {
	case both != run.Buckets.Size() || both != other.Buckets.Size():
		return ask + "No: " + strconv.Itoa(run.Buckets.Size()) + " vs " + strconv.Itoa(other.Buckets.Size()) + ", " + strconv.Itoa(both) + " shared."
	case both == 0:
		return ask + "Yes: none on either."
	}
	return ask + "Yes: " + strconv.Itoa(both) + " on both."
}

// Cell states of the overview grid.
const (
	cellNotRun = iota
	cellAbsent
	cellPresent
)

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

var cellText = [...]string{"not run", "no", "yes"}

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

// overviewTable has one row per bucket seen in the shown columns, columns oldest first. Rows whose state changes
// between columns come first, then the rest, newest column first. At most overviewRows rows are shown.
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
	b.WriteString("| Difference (seen on) |")
	rule := "| --- |"
	for _, ref := range cols {
		b.WriteString(" " + ref + " |")
		rule += " --- |"
	}
	b.WriteString("\n" + rule + "\n")
	for shown, n := range append(moving, steady...) {
		if shown == overviewRows {
			break
		}
		b.WriteString("| [" + listTitle(ids[n], catalogueEntry(ids[n]), listTitleMax) + "](" + baseURL + ":bucket/" + ids[n] + ") |")
		prev := cellNotRun
		for _, st := range rows[n] {
			text := cellText[st]
			if st != cellNotRun && prev != cellNotRun && st != prev {
				text = "**" + text + "**"
			}
			if st != cellNotRun {
				prev = st
			}
			b.WriteString(" " + text + " |")
		}
		b.WriteString("\n")
	}
	return b.String(), len(ids)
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

// pitch says what the product does and which Gno bugs it filed. Both lines are fixed text, so they hold for any data.
// Each is one row, and they share a paragraph with the headline and the tabs through hard breaks, since the page must fit one screen.
const pitch = "[releases](" + repoURL + ") deploys your realm on each Gno release and master, naming the first ref that breaks.\\\n" +
	"Gno bugs we filed: [#6612](" + issueURL + "6612), [#6613](" + issueURL + "6613), [#6614](" + issueURL + "6614), and a new trigger on [#5694](" + issueURL + "5694#issuecomment-7636894117)."

func renderOverview(mode string) string {
	if official == "" {
		return nav("") + "\n\nNo official runner is set yet.\n"
	}
	refs := orderedRefs()
	if len(refs) == 0 {
		return nav("") + "\n\nNo official run yet.\n"
	}
	cols := refs
	if len(cols) > overviewColumns {
		cols = cols[len(cols)-overviewColumns:]
	}
	table, total := overviewTable(mode, cols)
	tabs := overviewTabs(mode)
	if total > 0 {
		newest := refs[len(refs)-1]
		if n := len(bucketLines(newest, mode)); n > 0 {
			tabs += " [" + plural(n, mode+" difference") + " on " + newest + "](" + baseURL + ":differences)."
		}
		if total > overviewRows {
			tabs += " Showing " + strconv.Itoa(overviewRows) + " of " + strconv.Itoa(total) + " seen on these releases, changes first."
		}
	}
	return nav("") + "\n\n" + headline(mode, refs) + "\\\n" + pitch + "\\\n" + tabs + "\n\n" + table
}

func renderReleases(page int) string {
	if official == "" {
		return noOfficial("releases")
	}
	refs := orderedRefs()
	pages := pageCount(len(refs), releasesPerPage)
	if page > pages {
		return notFound()
	}
	end := len(refs) - (page-1)*releasesPerPage
	start := end - releasesPerPage
	if start < 0 {
		start = 0
	}
	var b strings.Builder
	b.WriteString(nav("releases") + "\n\n+n appeared and -n went away since the ref before. +0, -0 means none appeared or went away.\n\n")
	for i := end - 1; i >= start; i-- {
		var parts []string
		for _, mode := range modes {
			if run := officialRun(mode, refs[i]); run != nil {
				part := mode + " " + plural(run.Buckets.Size(), "difference")
				if prev := earlierRun(mode, refs[:i]); prev != nil {
					part += " (+" + strconv.Itoa(missingFrom(run, prev)) + ", -" + strconv.Itoa(missingFrom(prev, run)) + ")"
				}
				parts = append(parts, part)
			}
		}
		b.WriteString("- " + releaseLink(refs[i]) + ": " + strings.Join(parts, ", ") + "\n")
	}
	b.WriteString("\n" + pager("releases", page, pages, "Newer", "Older"))
	return b.String()
}

// earlierRun is the newest official run of a check among refs, or nil.
func earlierRun(mode string, refs []string) *Run {
	for i := len(refs) - 1; i >= 0; i-- {
		if run := officialRun(mode, refs[i]); run != nil {
			return run
		}
	}
	return nil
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
	pages := pageCount(len(lines), differencesPerPage)
	if page > pages {
		return notFound()
	}
	var b strings.Builder
	b.WriteString(nav("differences") + "\n\nDifferences")
	if newest != "" {
		b.WriteString(" on " + newest)
	}
	b.WriteString(".\n\n")
	if len(lines) == 0 {
		b.WriteString("No differences found.\n")
		return b.String()
	}
	end := page * differencesPerPage
	if end > len(lines) {
		end = len(lines)
	}
	for _, l := range lines[(page-1)*differencesPerPage : end] {
		b.WriteString(l + "\n")
	}
	b.WriteString("\n" + verdictLegend + "\n\n" + pager("differences", page, pages, "Previous", "Next"))
	return b.String()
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

func renderRelease(ref string, page int) string {
	var facts []string
	for _, mode := range modes {
		if run := officialRun(mode, ref); run != nil {
			f := mode + ": commit " + commitLink(run.GnoCommit) + ", " + plural(run.Cases, "case")
			if run.GoVersion != "" {
				f += ", " + run.GoVersion
			}
			facts = append(facts, f+".")
		}
	}
	lines := bucketLines(ref, "")
	pages := pageCount(len(lines), releaseBucketsPerPage)
	if page > pages {
		return notFound()
	}
	name := "Gno " + ref
	if _, tagged := refRank(ref); tagged {
		name = "Gno release " + ref
	}
	var b strings.Builder
	b.WriteString(nav("release") + "\n\n## " + name + "\n\n")
	if len(facts) == 0 {
		b.WriteString("No official run for this release.\n")
		return b.String()
	}
	b.WriteString(strings.Join(facts, " ") + "\n\n")
	if len(lines) == 0 {
		b.WriteString("No differences found.\n")
		return b.String()
	}
	end := page * releaseBucketsPerPage
	if end > len(lines) {
		end = len(lines)
	}
	b.WriteString(strings.Join(lines[(page-1)*releaseBucketsPerPage:end], "\n") + "\n")
	b.WriteString("\n" + verdictLegend + "\n\n" + pager("release/"+ref, page, pages, "Previous", "Next"))
	return b.String()
}

// sides names the two results of an example for a check, as the code box and its label show them.
func sides(mode string) (left, right string) {
	switch mode {
	case ModeLang:
		return "Go", "Gno"
	case ModePersist:
		return "one tx", "per op"
	}
	return "left", "right"
}

// legend says what the two sides of an example are for the check a bucket was seen in.
func legend(mode string) string {
	switch mode {
	case ModeLang:
		return "Go is what Go printed. Gno is what Gno printed. Lines starting with @ are the checked results."
	case ModePersist:
		return "Both sides run the same operations. one tx is one transaction or one crossing call. per op is one transaction each. " +
			"If one fails alone, one tx is not run and per op holds the error."
	}
	return "The two sides are the two results being compared, Go and Gno for lang, one transaction and many for persist."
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

func renderBucket(id, tab string, page int) string {
	info := catalogueEntry(id)
	labels, counts, cases := bucketSeries(id)
	if info == nil && !anyPositive(counts) {
		return notFound()
	}
	head := nav("bucket") + "\n\n" + bucketTabs(id, info, tab) + "\n\n"
	switch tab {
	case "":
		if page == 1 {
			return head + bucketSummary(id, info)
		}
	case "example":
		if info != nil && (info.Left != "" || info.Right != "") {
			return renderExample(id, info, head, page)
		}
	case "program":
		if info != nil && info.Program != "" {
			return renderProgram(id, info, head, page)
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
			return head + chartImage(id, ranLabels, ranCounts) + "\n"
		}
	case "releases":
		return renderBucketReleases(id, head, labels, counts, cases, page)
	}
	return notFound()
}

func bucketSummary(id string, info *BucketInfo) string {
	if info == nil {
		return "**" + id + "**\n\nThis bucket has no catalogue entry yet.\n"
	}
	out := "**" + id + "**: " + info.Title + ". Verdict: " + verdictLabel(info)
	if info.Issue > 0 {
		out += ", " + issueLink(info.Issue)
	}
	return out + "\n\n" + verdictLegend + "\n\n" + legend(bucketMode(id)) + "\n"
}

// codeRows wraps one line of an example into rows of a code box. mark is markWidth blanks for a line both sides share,
// the side's name. A continuation row shows ".." for its number, so a long line is never cut without a sign.
func codeRows(mark string, num, width int, text string) []string {
	parts := strings.Split(wrap(text), "\n")
	for i, p := range parts {
		n := strconv.Itoa(num)
		if i > 0 {
			n = ".."
		}
		parts[i] = mark + strings.Repeat(" ", width-len(n)) + n + " | " + p
	}
	return parts
}

// markWidth is the width of the side name column of an example, one blank after the name included.
const markWidth = 7

func mark(name string) string { return name + strings.Repeat(" ", markWidth-len(name)) }

func splitLines(s string) []string { return strings.Split(s, "\n") }

// numWidth is how many columns line numbers up to n take, at least two so ".." fits.
func numWidth(n int) int {
	if w := len(strconv.Itoa(n)); w > 2 {
		return w
	}
	return 2
}

// diffRows lines the two sides up by line number. A line that differs shows both sides, marked with their names.
// first is the row of the first difference and line its line number.
func diffRows(left, right string, names [2]string) (rows []string, first, line int) {
	l, r := splitLines(left), splitLines(right)
	n := len(l)
	if len(r) > n {
		n = len(r)
	}
	width := numWidth(n)
	first, line = -1, 0
	for i := 0; i < n; i++ {
		if i < len(l) && i < len(r) && l[i] == r[i] {
			rows = append(rows, codeRows(mark(""), i+1, width, l[i])...)
			continue
		}
		if first < 0 {
			first, line = len(rows), i+1
		}
		if i < len(l) {
			rows = append(rows, codeRows(mark(names[0]), i+1, width, l[i])...)
		}
		if i < len(r) {
			rows = append(rows, codeRows(mark(names[1]), i+1, width, r[i])...)
		}
	}
	if first < 0 {
		first = 0
	}
	return rows, first, line
}

// paged is the page of rows, in a code box under head. The pager shares head's paragraph, since a line of its own would push a full page off the screen.
func paged(view string, head string, rows []string, per, page int) string {
	pages := pageCount(len(rows), per)
	if page > pages {
		return notFound()
	}
	end := page * per
	if end > len(rows) {
		end = len(rows)
	}
	if pg := pager(view, page, pages, "Previous", "Next"); pg != "" {
		head += " " + pg
	}
	return strings.TrimSuffix(head, "\n") + "\n\n" + codeBlock(strings.Join(rows[(page-1)*per:end], "\n"))
}

// renderExample opens at the first line where the two sides differ, with a little context before it.
func renderExample(id string, info *BucketInfo, head string, page int) string {
	mode := exampleMode(id, info.Ref)
	l, r := sides(mode)
	rows, first, line := diffRows(info.Left, info.Right, [2]string{l, r})
	start := first - diffContextRows
	if start < 0 {
		start = 0
	}
	label := "**Example**"
	per := exampleRowsPerPage
	if info.Ref != "" {
		label += " from " + releaseLink(info.Ref)
		if run := officialRun(mode, info.Ref); run != nil && !run.Buckets.Has(id) {
			label += " (the latest run there no longer shows it)"
			per-- // the note makes the label two rows
		}
	}
	if page == 1 && line == 0 {
		label += ": " + l + " and " + r + " are the same."
	} else if page == 1 {
		label += ": " + l + " and " + r + " first differ at line " + strconv.Itoa(line) + "."
	} else {
		label += ", continued."
	}
	return paged("bucket/"+id+"/example", head+label, rows[start:], per, page)
}

func renderProgram(id string, info *BucketInfo, head string, page int) string {
	lines := splitLines(info.Program)
	var rows []string
	for i, l := range lines {
		rows = append(rows, codeRows("", i+1, numWidth(len(lines)), l)...)
	}
	return paged("bucket/"+id+"/program", head+"**Program**", rows, programRowsPerPage, page)
}

func renderBucketReleases(id, head string, labels []string, counts, cases []int, page int) string {
	pages := pageCount(len(labels), bucketReleasesPerPage)
	if page > pages {
		return notFound()
	}
	end := len(labels) - (page-1)*bucketReleasesPerPage
	start := end - bucketReleasesPerPage
	if start < 0 {
		start = 0
	}
	var b strings.Builder
	b.WriteString(head)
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

// wrap breaks lines longer than wrapAt so an example is never cut off at the edge of its box. Tabs become four spaces, since a box shows a tab eight wide.
func wrap(s string) string {
	var out []string
	for _, line := range strings.Split(strings.ReplaceAll(s, "\t", "    "), "\n") {
		runes := []rune(line)
		for len(runes) > wrapAt {
			n := wrapAt
			window := string(runes[:wrapAt])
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

func renderRunner(addr address, page int) string {
	var b strings.Builder
	b.WriteString(nav("runner") + "\n\n**Runner `" + addr.String() + "`")
	if addr == official {
		b.WriteString(" is the official runner.")
	}
	b.WriteString("**\n\n")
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
	pages := pageCount(len(lines), runnerRunsPerPage)
	if page > pages {
		return notFound()
	}
	end := page * runnerRunsPerPage
	if end > len(lines) {
		end = len(lines)
	}
	b.WriteString(strings.Join(lines[(page-1)*runnerRunsPerPage:end], "\n") + "\n\n")
	b.WriteString(pager("runner/"+addr.String(), page, pages, "Newer", "Older"))
	return b.String()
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
