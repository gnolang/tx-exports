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

// Render serves gnoweb: "", release/<ref>, bucket/<id>, runner/<address>.
func Render(path string) string {
	kind, arg, _ := strings.Cut(path, "/")
	switch {
	case path == "":
		return renderHome()
	case kind == "release" && validToken(arg, maxRef):
		return renderRelease(arg)
	case kind == "bucket" && validKebab(arg):
		return renderBucket(arg)
	case kind == "runner" && address(arg).IsValid():
		return renderRunner(address(arg))
	}
	return "# Not found\n\n[Back to the scoreboard](" + baseURL + ")\n"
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

const intro = "Doppelgopher is a differential tester for the GnoVM. It checks that Gno does what Go and its own rules say, " +
	"and reports every difference it finds. Its source and method are at [github.com/Aureliolo/doppelgopher](" + repoURL + ").\n\n" +
	"## What it checks\n\n" +
	"- **lang** runs random programs that are valid in both languages under real Go and under Gno. Any difference in output, panic or exit is a finding.\n" +
	"- **persist** runs random realms with tangled state as one transaction, as one transaction per operation and as one crossing call. Any difference in state, panic or error is a finding.\n\n" +
	"## How to read the numbers\n\n" +
	"- **Cases** is how many generated programs or realms ran. Most match, and the rest land in buckets.\n" +
	"- **Buckets** group differing cases by cause. A bucket's number is how many cases landed in it.\n" +
	"- **New** is a difference on no list yet.\n" +
	"- **Found by Doppelgopher** is a difference whose GitHub issue was filed from this tool's own findings.\n" +
	"- **Known** is a difference that already has an issue filed by someone else.\n" +
	"- **Intended** is a difference Gno documents as deliberate, with a link to the compatibility doc.\n" +
	"- **Uncatalogued** is a bucket the catalogue has no entry for yet.\n" +
	"- The **catalogue owner** is the address that deployed this realm. Only it writes bucket titles, verdicts and examples.\n" +
	"- The **official runner** is the one address whose runs fill these tables and charts. Runs from other addresses show on their own runner page only.\n\n"

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Doppelgopher scoreboard\n\n")
	b.WriteString(intro)
	if official == "" {
		b.WriteString("## Latest results\n\nNo official runner is set yet.\n\n## Who runs this\n\n- Catalogue owner: " + deployer.String() + "\n")
		return b.String()
	}
	refs := orderedRefs()
	var last *Run
	for _, ref := range refs {
		for _, mode := range modes {
			if run := officialRun(mode, ref); run != nil && (last == nil || run.Time >= last.Time) {
				last = run
			}
		}
	}
	b.WriteString("## Latest results\n\n")
	b.WriteString("The official runner submits a run every night.")
	if last != nil {
		b.WriteString(" The latest official run is from " + when(last.Time) + ".")
	}
	b.WriteString(" Releases run from oldest to newest, with master last. ")
	b.WriteString("Rows are often equal across releases. That is expected: the same programs ran on each release, and Gno behaved the same. " +
		"A change in Gno shows up as a difference between releases.\n")
	for _, ref := range refs {
		b.WriteString("\n### [" + ref + "](" + baseURL + ":release/" + ref + ")\n\n")
		for _, mode := range modes {
			run := officialRun(mode, ref)
			if run == nil {
				continue
			}
			n := tally(run)
			b.WriteString("- **" + mode + "**, " + when(run.Time) + ", commit " + commitLink(run.GnoCommit) + ": " +
				plural(run.Cases, "case") + ", " + plural(run.Buckets.Size(), "bucket") + ". " +
				strconv.Itoa(n[VerdictNew]) + " new, " + strconv.Itoa(n["found"]) + " found by Doppelgopher, " +
				strconv.Itoa(n[VerdictKnown]) + " known, " + strconv.Itoa(n[VerdictIntended]) + " intended, " +
				strconv.Itoa(n["uncatalogued"]) + " uncatalogued.\n")
		}
	}
	if len(refs) > 0 {
		newest := refs[len(refs)-1]
		b.WriteString("\n## Differences on " + newest + "\n\nEach one opens an example program with the Go and Gno results.\n\n")
		writeBuckets(&b, newest)
	}
	b.WriteString("\n## Who runs this\n\n")
	b.WriteString("- Catalogue owner: " + deployer.String() + "\n")
	b.WriteString("- Official runner: [" + official.String() + "](" + baseURL + ":runner/" + official.String() + ")\n\n")
	b.WriteString(plural(runs.Size(), "run") + " from " + plural(byRunner.Size(), "runner") + " are stored.\n")
	return b.String()
}

// writeBuckets lists the buckets of the official runs of a release, one line each.
func writeBuckets(b *strings.Builder, ref string) {
	for _, mode := range modes {
		run := officialRun(mode, ref)
		if run == nil || run.Buckets.Size() == 0 {
			continue
		}
		b.WriteString("**" + mode + "**\n\n")
		run.Buckets.Iterate("", "", func(id string, count any) bool {
			info := catalogueEntry(id)
			b.WriteString("- [" + id + "](" + baseURL + ":bucket/" + id + "): " + plural(count.(int), "case") + ", " + verdictLabel(info))
			if info != nil && info.Issue > 0 {
				b.WriteString(", " + issueLink(info.Issue))
			}
			b.WriteString(".")
			if info != nil {
				b.WriteString(" " + info.Title)
			}
			b.WriteString("\n")
			return false
		})
		b.WriteString("\n")
	}
}

func renderRelease(ref string) string {
	var b strings.Builder
	b.WriteString("# Gno release " + ref + "\n\n[Back to the scoreboard](" + baseURL + ")\n")
	found := false
	for _, mode := range modes {
		run := officialRun(mode, ref)
		if run == nil {
			continue
		}
		found = true
		b.WriteString("\n## " + mode + "\n\n")
		b.WriteString("- Run " + strconv.Itoa(run.ID) + " on " + when(run.Time) + "\n")
		b.WriteString("- Commit " + commitLink(run.GnoCommit) + "\n")
		b.WriteString("- Seed " + strconv.FormatInt(run.Seed, 10) + ", " + plural(run.Cases, "case") + "\n")
		if run.GoVersion != "" {
			b.WriteString("- Go " + run.GoVersion + "\n")
		}
		b.WriteString("\n")
		if run.Buckets.Size() == 0 {
			b.WriteString("No differences found.\n")
			continue
		}
		run.Buckets.Iterate("", "", func(id string, count any) bool {
			info := catalogueEntry(id)
			b.WriteString("- [" + id + "](" + baseURL + ":bucket/" + id + ") (" + plural(count.(int), "case") + "): " + verdictLabel(info))
			if info != nil && info.Issue > 0 {
				b.WriteString(", " + issueLink(info.Issue))
			}
			b.WriteString(".")
			if info != nil {
				b.WriteString(" " + info.Title)
			}
			b.WriteString("\n")
			return false
		})
	}
	if !found {
		b.WriteString("\nNo official run for this release.\n")
	}
	return b.String()
}

// legend says what Left and Right mean for the check a bucket was seen in.
func legend(mode string) string {
	switch mode {
	case ModeLang:
		return "Left is what Go printed. Right is what Gno printed. Lines starting with @ are the checked results."
	case ModePersist:
		return "Both sides run the same operations on the same realm. Left is the run as one transaction. " +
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

func renderBucket(id string) string {
	info := catalogueEntry(id)
	labels, counts := bucketSeries(id)
	if info == nil && !anyPositive(counts) {
		return "# Not found\n\n[Back to the scoreboard](" + baseURL + ")\n"
	}
	if len(labels) > chartMax {
		labels, counts = labels[len(labels)-chartMax:], counts[len(counts)-chartMax:]
	}
	var b strings.Builder
	b.WriteString("# " + id + "\n\n[Back to the scoreboard](" + baseURL + ")\n\n")
	if info == nil {
		b.WriteString("This bucket has no catalogue entry yet.\n\n")
	} else {
		b.WriteString("## Verdict\n\n**" + info.Title + "**\n\nVerdict: " + verdictLabel(info) + "\n\n")
		if info.Issue > 0 {
			b.WriteString("Issue: " + issueLink(info.Issue) + "\n\n")
		}
		b.WriteString("## Example\n\n" + legend(bucketMode(id)) + "\n\n")
		b.WriteString("**Program**\n\n" + codeBlock(info.Program) + "\n")
		b.WriteString("**Left**\n\n" + codeBlock(wrap(info.Left)) + "\n")
		b.WriteString("**Right**\n\n" + codeBlock(wrap(info.Right)) + "\n")
	}
	if len(labels) > 0 {
		b.WriteString("## Cases per release\n\n")
		b.WriteString(chartImage(id, labels, counts) + "\n\n")
		b.WriteString("| Release | Cases |\n|---|---|\n")
		for i, l := range labels {
			b.WriteString("| [" + l + "](" + baseURL + ":release/" + l + ") | " + strconv.Itoa(counts[i]) + " |\n")
		}
	}
	return b.String()
}

// wrap breaks lines longer than wrapAt so a result is never cut off at the edge of its box.
func wrap(s string) string {
	var out []string
	for _, line := range strings.Split(s, "\n") {
		for len(line) > wrapAt {
			cut := strings.LastIndex(line[:wrapAt], " ")
			if cut <= 0 {
				cut = wrapAt
			}
			out = append(out, line[:cut])
			line = strings.TrimLeft(line[cut:], " ")
		}
		out = append(out, line)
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

func renderRunner(addr address) string {
	var b strings.Builder
	b.WriteString("# Runner " + addr.String() + "\n\n[Back to the scoreboard](" + baseURL + ")\n\n")
	if addr == official {
		b.WriteString("This is the official runner.\n\n")
	}
	v := byRunner.Get(addr.String())
	if v == nil {
		b.WriteString("No runs from this address.\n")
		return b.String()
	}
	b.WriteString("## Runs\n\nThe newest " + strconv.Itoa(pageLimit) + " at most, newest first.\n\n")
	v.(*avl.Tree).ReverseIterateByOffset(0, pageLimit, func(_ string, r any) bool {
		run := r.(*Run)
		b.WriteString("- Run " + strconv.Itoa(run.ID) + ", " + when(run.Time) + ", " + run.Mode + " on " + run.GnoRef +
			", commit " + commitLink(run.GnoCommit) + ", seed " + strconv.FormatInt(run.Seed, 10) +
			", " + plural(run.Cases, "case") + ", " + plural(run.Buckets.Size(), "bucket") + "\n")
		return false
	})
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
