package doppelgopher

import (
	"strconv"
	"strings"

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
			n[info.Verdict]++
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

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Doppelgopher scoreboard\n\n")
	b.WriteString("Catalogue owner: " + deployer.String() + "\n\n")
	b.WriteString("Differential tests of the GnoVM. Each row is the latest official run for one check on one Gno release.\n\n")
	if official == "" {
		b.WriteString("No official runner is set yet.\n")
		return b.String()
	}
	b.WriteString("| Check | Release | Commit | Cases | Buckets | New | Known | Intended | Uncatalogued |\n")
	b.WriteString("|---|---|---|---|---|---|---|---|---|\n")
	refOrder.ReverseIterate("", "", func(_ string, v any) bool {
		ref := v.(string)
		for _, mode := range modes {
			run := officialRun(mode, ref)
			if run == nil {
				continue
			}
			n := tally(run)
			b.WriteString("| " + mode + " | [" + ref + "](" + baseURL + ":release/" + ref + ") | " + shortCommit(run) +
				" | " + strconv.Itoa(run.Cases) + " | " + strconv.Itoa(run.Buckets.Size()) +
				" | " + strconv.Itoa(n[VerdictNew]) + " | " + strconv.Itoa(n[VerdictKnown]) +
				" | " + strconv.Itoa(n[VerdictIntended]) + " | " + strconv.Itoa(n["uncatalogued"]) + " |\n")
		}
		return false
	})
	b.WriteString("\nOfficial runner: [" + official.String() + "](" + baseURL + ":runner/" + official.String() + ")\n\n")
	b.WriteString(strconv.Itoa(runs.Size()) + " runs from " + strconv.Itoa(byRunner.Size()) + " runners are stored.\n")
	return b.String()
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
		b.WriteString("Run " + strconv.Itoa(run.ID) + ", commit " + run.GnoCommit + ", seed " + strconv.FormatInt(run.Seed, 10) +
			", " + strconv.Itoa(run.Cases) + " cases")
		if run.GoVersion != "" {
			b.WriteString(", Go " + run.GoVersion)
		}
		b.WriteString("\n\n")
		if run.Buckets.Size() == 0 {
			b.WriteString("No differences found.\n")
			continue
		}
		b.WriteString("| Bucket | Verdict | Issue | Cases | Title |\n|---|---|---|---|---|\n")
		run.Buckets.Iterate("", "", func(id string, count any) bool {
			verdict, issue, title := "uncatalogued", "-", ""
			if info := catalogueEntry(id); info != nil {
				verdict, title = info.Verdict, info.Title
				if info.Issue > 0 {
					issue = "[#" + strconv.Itoa(info.Issue) + "](" + issueURL + strconv.Itoa(info.Issue) + ")"
				}
			}
			b.WriteString("| [" + id + "](" + baseURL + ":bucket/" + id + ") | " + verdict + " | " + issue +
				" | " + strconv.Itoa(count.(int)) + " | " + title + " |\n")
			return false
		})
	}
	if !found {
		b.WriteString("\nNo official run for this release.\n")
	}
	return b.String()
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
		b.WriteString("**" + info.Title + "**\n\nVerdict: " + info.Verdict + "\n\n")
		if info.Issue > 0 {
			b.WriteString("Issue: [#" + strconv.Itoa(info.Issue) + "](" + issueURL + strconv.Itoa(info.Issue) + ")\n\n")
		}
		b.WriteString("## Example\n\nLeft is Go, or one transaction. Right is Gno, or many transactions.\n\n")
		for _, part := range [][2]string{{"Program", info.Program}, {"Left", info.Left}, {"Right", info.Right}} {
			b.WriteString("**" + part[0] + "**\n\n" + codeBlock(part[1]) + "\n")
		}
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

// bucketSeries reads official runs only, oldest release first, for every
// release that has an official run. The caller cuts it to the chart window.
func bucketSeries(id string) (labels []string, counts []int) {
	refOrder.Iterate("", "", func(_ string, v any) bool {
		ref := v.(string)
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
		return false
	})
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
	b.WriteString("| Run | Check | Release | Commit | Seed | Cases | Buckets |\n|---|---|---|---|---|---|---|\n")
	v.(*avl.Tree).ReverseIterateByOffset(0, pageLimit, func(_ string, r any) bool {
		run := r.(*Run)
		b.WriteString("| " + strconv.Itoa(run.ID) + " | " + run.Mode + " | " + run.GnoRef + " | " + shortCommit(run) +
			" | " + strconv.FormatInt(run.Seed, 10) + " | " + strconv.Itoa(run.Cases) + " | " + strconv.Itoa(run.Buckets.Size()) + " |\n")
		return false
	})
	return b.String()
}

func shortCommit(run *Run) string {
	return run.GnoCommit[:8]
}

// codeBlock fences s with more backticks than any run inside it.
func codeBlock(s string) string {
	longest, cur := 0, 0
	for i := 0; i < len(s); i++ {
		if s[i] == '`' {
			cur++
			if cur > longest {
				longest = cur
			}
		} else {
			cur = 0
		}
	}
	n := 3
	if longest >= n {
		n = longest + 1
	}
	fence := strings.Repeat("`", n)
	return fence + "\n" + s + "\n" + fence + "\n"
}
