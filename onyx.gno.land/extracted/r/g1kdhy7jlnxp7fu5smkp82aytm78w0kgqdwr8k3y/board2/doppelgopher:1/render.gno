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

// Render serves gnoweb. Views: "", releases[/page], differences[/page], about.
// Details: release/<ref>[/page], bucket/<id>[/example[/page]|/chart|/releases[/page]], runner/<address>[/page].
func Render(path string) string {
	kind, arg, _ := strings.Cut(path, "/")
	switch {
	case path == "":
		return renderOverview()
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

// tally counts a run's buckets by catalogue verdict. A bucket missing from the
// catalogue is uncatalogued.
func tally(run *Run) (n map[string]int) {
	n = map[string]int{}
	run.Buckets.Iterate("", "", func(id string, _ any) bool {
		if info := catalogueEntry(id); info != nil {
			if info.Found {
				n["found"]++
			} else {
				n[info.Verdict]++
			}
		} else {
			n["uncatalogued"]++
		}
		return false
	})
	return n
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
	wrapAt    = 72
)

// verdictLabel is how a catalogue verdict reads on a page.
func verdictLabel(info *BucketInfo) string {
	switch {
	case info == nil:
		return "uncatalogued"
	case info.Found:
		return "found by Doppelgopher"
	}
	return info.Verdict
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

const nightWindow = 6 * 3600

const (
	releasesPerPage       = 5
	differencesPerPage    = 5
	releaseBucketsPerPage = 2
	runnerRunsPerPage     = 3
	exampleLinesPerPage   = 6
	bucketReleasesPerPage = 5
)

const about = "A differential tester for the GnoVM. Source and method: [github.com/Aureliolo/doppelgopher](" + repoURL + ").\n\n" +
	"- **lang** runs random programs under Go and Gno. Any difference in output, panic or exit counts.\n" +
	"- **persist** runs random realms as one transaction, as many and as one crossing call. Any difference counts.\n\n"

const glossary = "A **bucket** groups differing cases by one cause. It is **new** (on no list), **found** (issue filed from this tool), " +
	"**known** (issue filed by others), **intended** (documented by Gno) or **uncatalogued**. Only the official runner's runs count"

func renderAbout() string {
	var b strings.Builder
	b.WriteString(nav("about") + "\n\n# About Doppelgopher\n\n" + about + glossary)
	if official != "" {
		b.WriteString(": [" + official.String() + "](" + baseURL + ":runner/" + official.String() + ")")
	}
	b.WriteString(".\n")
	return b.String()
}

// runSummary is the one-line result of a run. at is " on <release link>".
func runSummary(run *Run, at string) string {
	n := tally(run)
	return "- **" + run.Mode + "**" + at + ": " + plural(run.Cases, "case") + ", " + plural(run.Buckets.Size(), "bucket") + ": " +
		strconv.Itoa(n[VerdictNew]) + " new, " + strconv.Itoa(n["found"]) + " found, " +
		strconv.Itoa(n[VerdictKnown]) + " known, " + strconv.Itoa(n[VerdictIntended]) + " intended, " +
		strconv.Itoa(n["uncatalogued"]) + " uncatalogued.\n"
}

func releaseLink(ref string) string {
	return "[" + ref + "](" + baseURL + ":release/" + ref + ")"
}

func noOfficial(view string) string {
	return nav(view) + "\n\nNo official runner is set yet.\n"
}

func renderOverview() string {
	var b strings.Builder
	b.WriteString(nav("") + "\n\n# Doppelgopher scoreboard\n\n")
	b.WriteString("Doppelgopher is a differential tester for the GnoVM. It runs the same programs under Go and Gno, and the same realms in one " +
		"transaction and in many. [About](" + baseURL + ":about) has the method and the glossary.\n\n")
	if official == "" {
		b.WriteString("No official runner is set yet.\n")
		return b.String()
	}
	refs := orderedRefs()
	var lines []string
	var last int64
	for _, mode := range modes {
		var newest *Run
		at := ""
		var latest int64
		for _, ref := range refs {
			if run := officialRun(mode, ref); run != nil && run.Time > latest {
				latest = run.Time
			}
		}
		// The nightly sends refs one after another, so one night spans a window: within it master, then the newest release, wins.
		for i := len(refs) - 1; i >= 0 && newest == nil; i-- {
			if run := officialRun(mode, refs[i]); run != nil && run.Time > latest-nightWindow {
				newest, at = run, refs[i]
			}
		}
		if newest != nil {
			lines = append(lines, runSummary(newest, " on "+releaseLink(at)))
			if newest.Time > last {
				last = newest.Time
			}
		}
	}
	b.WriteString("The official runner submits a run every night.")
	if last > 0 {
		b.WriteString(" The latest official run is from " + when(last) + ".")
	}
	b.WriteString("\n\n" + strings.Join(lines, ""))
	return b.String()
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
	b.WriteString(nav("releases") + "\n\n# Releases\n\n")
	for _, ref := range refs[start:end] {
		var parts []string
		for _, mode := range modes {
			if run := officialRun(mode, ref); run != nil {
				parts = append(parts, mode+" "+plural(run.Buckets.Size(), "bucket")+" ("+strconv.Itoa(tally(run)[VerdictNew])+" new)")
			}
		}
		b.WriteString("- " + releaseLink(ref) + ": " + strings.Join(parts, ", ") + "\n")
	}
	b.WriteString("\n" + pager("releases", page, pages, "Newer", "Older"))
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
		lines = bucketLines(newest)
	}
	pages := pageCount(len(lines), differencesPerPage)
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
	end := page * differencesPerPage
	if end > len(lines) {
		end = len(lines)
	}
	for _, l := range lines[(page-1)*differencesPerPage : end] {
		b.WriteString(l + "\n")
	}
	b.WriteString("\n" + pager("differences", page, pages, "Previous", "Next"))
	return b.String()
}

// bucketLines is one line per bucket of the official runs of a release, with its check named.
func bucketLines(ref string) []string {
	var out []string
	for _, mode := range modes {
		run := officialRun(mode, ref)
		if run == nil {
			continue
		}
		run.Buckets.Iterate("", "", func(id string, count any) bool {
			info := catalogueEntry(id)
			line := "- [" + id + "](" + baseURL + ":bucket/" + id + ") (" + mode + "): " + plural(count.(int), "case") + ", " + verdictLabel(info)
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
			f := "- " + mode + ": run " + strconv.Itoa(run.ID) + " on " + when(run.Time) + ", commit " + commitLink(run.GnoCommit) +
				", seed " + strconv.FormatInt(run.Seed, 10) + ", " + plural(run.Cases, "case")
			if run.GoVersion != "" {
				f += ", " + run.GoVersion
			}
			facts = append(facts, f)
		}
	}
	lines := bucketLines(ref)
	pages := pageCount(len(lines), releaseBucketsPerPage)
	if page > pages {
		return notFound()
	}
	var b strings.Builder
	b.WriteString(nav("release") + "\n\n# Gno release " + ref + "\n\n")
	if len(facts) == 0 {
		b.WriteString("No official run for this release.\n")
		return b.String()
	}
	b.WriteString(strings.Join(facts, "\n") + "\n\n")
	if len(lines) == 0 {
		b.WriteString("No differences found.\n")
		return b.String()
	}
	end := page * releaseBucketsPerPage
	if end > len(lines) {
		end = len(lines)
	}
	b.WriteString(strings.Join(lines[(page-1)*releaseBucketsPerPage:end], "\n") + "\n")
	b.WriteString("\n" + pager("release/"+ref, page, pages, "Previous", "Next"))
	return b.String()
}

// legend says what Left and Right mean for the check a bucket was seen in.
func legend(mode string) string {
	switch mode {
	case ModeLang:
		return "Left is what Go printed. Right is what Gno printed. Lines starting with @ are the checked results."
	case ModePersist:
		return "Both sides run the same operations on the same realm. Left is the run as one transaction or as one crossing call. " +
			"Right is the run with one transaction per operation. " +
			"When an operation fails as a transaction of its own there is nothing to compare, so Left says it was not run and Right holds the error."
	}
	return "Left and Right are the two results being compared, Go and Gno for lang, one transaction and many for persist."
}

// bucketMode is the check whose official runs contain the bucket, or "".
func bucketMode(id string) string {
	for _, ref := range orderedRefs() {
		for _, mode := range modes {
			if run := officialRun(mode, ref); run != nil && run.Buckets.Has(id) {
				return mode
			}
		}
	}
	return ""
}

// bucketTabs is the second line of a bucket page, in the style of nav. Without a catalogue entry there is no example.
func bucketTabs(id string, hasExample bool, current string) string {
	tabs := [][2]string{{"", "Summary"}, {"example", "Example"}, {"chart", "Chart"}, {"releases", "Releases"}}
	var parts []string
	for _, t := range tabs {
		switch {
		case t[0] == "example" && !hasExample:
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
	labels, counts := bucketSeries(id)
	if info == nil && !anyPositive(counts) {
		return notFound()
	}
	head := nav("bucket") + "\n\n" + bucketTabs(id, info != nil, tab) + "\n\n"
	switch tab {
	case "":
		if page == 1 {
			return head + bucketSummary(id, info)
		}
	case "example":
		if info != nil {
			return renderExample(id, info, head, page)
		}
	case "chart":
		if page == 1 {
			if len(labels) > chartMax {
				labels, counts = labels[len(labels)-chartMax:], counts[len(counts)-chartMax:]
			}
			return head + chartImage(id, labels, counts) + "\n"
		}
	case "releases":
		return renderBucketReleases(id, head, labels, counts, page)
	}
	return notFound()
}

func bucketSummary(id string, info *BucketInfo) string {
	if info == nil {
		return "# " + id + "\n\nThis bucket has no catalogue entry yet.\n"
	}
	out := "# " + id + "\n\n**" + info.Title + "**\n\nVerdict: " + verdictLabel(info)
	if info.Issue > 0 {
		out += ", " + issueLink(info.Issue)
	}
	return out + "\n\n" + legend(bucketMode(id)) + "\n"
}

// renderExample pages the three example texts one after the other, exampleLinesPerPage lines to a page.
func renderExample(id string, info *BucketInfo, head string, page int) string {
	type part struct{ label, text string }
	var pages []part
	for _, p := range []part{{"Program", info.Program}, {"Left", info.Left}, {"Right", info.Right}} {
		lines := strings.Split(wrap(p.text), "\n")
		for from := 0; from == 0 || from < len(lines); from += exampleLinesPerPage {
			to := from + exampleLinesPerPage
			if to > len(lines) {
				to = len(lines)
			}
			label := "**" + p.label + "**"
			if len(lines) > exampleLinesPerPage {
				label += " (lines " + strconv.Itoa(from+1) + " to " + strconv.Itoa(to) + " of " + strconv.Itoa(len(lines)) + ")"
			}
			pages = append(pages, part{label, strings.Join(lines[from:to], "\n")})
		}
	}
	if page > len(pages) {
		return notFound()
	}
	p := pages[page-1]
	// The pager shares the label's line: a line of its own would push a full page off the screen.
	line := p.label
	if pg := pager("bucket/"+id+"/example", page, len(pages), "Previous", "Next"); pg != "" {
		line += ". " + strings.TrimSuffix(pg, "\n")
	}
	return head + line + "\n\n" + codeBlock(p.text)
}

func renderBucketReleases(id, head string, labels []string, counts []int, page int) string {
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
	for i := start; i < end; i++ {
		b.WriteString("- [" + labels[i] + "](" + baseURL + ":release/" + labels[i] + "): " + plural(counts[i], "case") + "\n")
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
// for every release that has an official run. The caller cuts it to the chart window.
func bucketSeries(id string) (labels []string, counts []int) {
	for _, ref := range orderedRefs() {
		seen, total := false, 0
		for _, mode := range modes {
			run := officialRun(mode, ref)
			if run == nil {
				continue
			}
			seen = true
			if c := run.Buckets.Get(id); c != nil {
				total += c.(int)
			}
		}
		if seen {
			labels = append(labels, ref)
			counts = append(counts, total)
		}
	}
	return labels, counts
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
	// The address is not in the heading, where it would wrap to three lines.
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
		lines = append(lines, "- Run "+strconv.Itoa(run.ID)+", "+when(run.Time)+", "+run.Mode+" on "+run.GnoRef+
			", commit "+commitLink(run.GnoCommit)+", seed "+strconv.FormatInt(run.Seed, 10)+
			", "+plural(run.Cases, "case")+", "+plural(run.Buckets.Size(), "bucket"))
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
