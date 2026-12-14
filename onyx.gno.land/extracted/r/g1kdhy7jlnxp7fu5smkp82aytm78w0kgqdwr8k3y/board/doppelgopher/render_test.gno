package doppelgopher

import (
	"encoding/base64"
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
)

const (
	commit2 = "2222222222222222222222222222222222222222"
	snippet = "package main\n\nfunc main() { println(``` ) }"
)

// seed stores two official releases, a later official run that replaces one of
// them, and runs from another runner that must never reach official views.
func seed(cur realm) {
	reset()
	deployer = carol
	official = alice
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "map-order", "Map iteration order differs", "intended", 0, false, snippet, "a b", "b a")
	SetBucket(cross(cur), "slice-cap", "Append growth differs", "known", 4242, false, "prog", "cap=4", "cap=8")
	SetBucket(cross(cur), "fresh-bug", "Fresh bug", "new", 0, false, "prog", "1", "2")
	SetBucket(cross(cur), "own-find", "Found by the tool", "known", 77, true, "prog", "1", "2")

	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.7.1", commit, "go1.26.0", 1, 100, "map-order:5;slice-cap:10")
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 2, 100, "map-order:9")
	Submit(cross(cur), "lang", "v1.8.1", commit2, "go1.27.4", 3, 100, "fresh-bug:2;map-order:5;own-find:4;slice-cap:3;zero-day:1")
	Submit(cross(cur), "persist", "v1.8.1", commit2, "", 4, 50, "")
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 5, 100, "slice-cap:99")
	Submit(cross(cur), "lang", "v1.9.0", commit, "go1.27.4", 6, 100, "slice-cap:50")
}

func hasLine(t *testing.T, page, line string) {
	t.Helper()
	uassert.True(t, strings.Contains("\n"+page, "\n"+line+"\n"), "missing line: "+line)
}

func stamp() string { return when(time.Now().Unix()) }

func commitURLOf(c string) string { return "https://github.com/gnolang/gno/commit/" + c }

func TestReleasesShowsLatestOfficialRunPerModeAndRelease(cur realm, t *testing.T) {
	seed(cur)
	page := Render("releases")
	hasLine(t, page, "- **lang**, "+stamp()+", commit [22222222]("+commitURLOf(commit2)+"): 100 cases, 5 buckets. 1 new, 1 found by Doppelgopher, 1 known, 1 intended, 1 uncatalogued.")
	hasLine(t, page, "- **persist**, "+stamp()+", commit [22222222]("+commitURLOf(commit2)+"): 50 cases, 0 buckets. 0 new, 0 found by Doppelgopher, 0 known, 0 intended, 0 uncatalogued.")
	hasLine(t, page, "- **lang**, "+stamp()+", commit [01234567]("+commitURLOf(commit)+"): 100 cases, 2 buckets. 0 new, 0 found by Doppelgopher, 1 known, 1 intended, 0 uncatalogued.")
	hasLine(t, page, "### [v1.8.1]("+baseURL+":release/v1.8.1)")
	uassert.False(t, strings.Contains(page, "v1.9.0"), "a release with only other runners must not appear")
	about := Render("about")
	hasLine(t, about, "- Official runner: ["+alice.String()+"]("+baseURL+":runner/"+alice.String()+")")
	hasLine(t, about, "6 runs from 2 runners are stored.")
}

func TestOverviewShowsTheLatestRunOfEachCheck(cur realm, t *testing.T) {
	seed(cur)
	page := Render("")
	hasLine(t, page, "- **lang** on [v1.8.1]("+baseURL+":release/v1.8.1), "+stamp()+", commit [22222222]("+commitURLOf(commit2)+"): 100 cases, 5 buckets. 1 new, 1 found by Doppelgopher, 1 known, 1 intended, 1 uncatalogued.")
	hasLine(t, page, "- **persist** on [v1.8.1]("+baseURL+":release/v1.8.1), "+stamp()+", commit [22222222]("+commitURLOf(commit2)+"): 50 cases, 0 buckets. 0 new, 0 found by Doppelgopher, 0 known, 0 intended, 0 uncatalogued.")
	uassert.False(t, strings.Contains(page, "v1.7.1"), "only the newest run of each check")
	uassert.True(t, strings.Contains(page, "A **bucket** groups"))
}

func TestAboutExplainsTheBoard(cur realm, t *testing.T) {
	seed(cur)
	page := Render("about") + Render("releases")
	for _, want := range []string{
		"[github.com/Aureliolo/doppelgopher](https://github.com/Aureliolo/doppelgopher)",
		"- **lang** runs random programs",
		"- **persist** runs random realms",
		"- **Cases** is", "- **Buckets** group", "- **New** is", "- **Found by Doppelgopher** is",
		"- **Known** is", "- **Intended** is", "- **Uncatalogued** is",
		"- The **catalogue owner** is", "- The **official runner** is",
		"Rows are often equal across releases. That is expected",
		"A change in Gno shows up as a difference between releases.",
	} {
		uassert.True(t, strings.Contains(page, want), "intro lacks: "+want)
	}
}

func TestOverviewSaysRunsAreNightlyAndShowsTheLatestRunDate(cur realm, t *testing.T) {
	seed(cur)
	page := Render("")
	uassert.True(t, strings.Contains(page, "submits a run every night"))
	uassert.True(t, strings.Contains(page, "The latest official run is from "+stamp()+"."))
	uassert.True(t, strings.Contains(Render("release/v1.8.1"), "- Run 3 on "+stamp()))
	uassert.True(t, strings.Contains(Render("runner/"+bob.String()), "Run 6, "+stamp()+", lang on v1.9.0"))
}

func TestRunsStoreTheBlockTime(cur realm, t *testing.T) {
	seed(cur)
	run := officialRun("lang", "v1.8.1")
	uassert.Equal(t, time.Now().Unix(), run.Time)
	uassert.True(t, run.Time > 0)
}

func TestHomeGrammarForOneRunner(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1", commit, "", 1, 10, "")
	hasLine(t, Render("about"), "1 run from 1 runner are stored.")
	Submit(cross(cur), "lang", "v2", commit, "", 1, 10, "")
	hasLine(t, Render("about"), "2 runs from 1 runner are stored.")
	uassert.True(t, strings.Contains(Render(""), "10 cases, 0 buckets"))
	uassert.True(t, strings.Contains(plural(1, "bucket"), "1 bucket") && !strings.Contains(plural(1, "bucket"), "buckets"))
}

func TestDifferencesListsTheNewestRelease(cur realm, t *testing.T) {
	seed(cur)
	page := Render("differences")
	hasLine(t, page, "# Differences on v1.8.1")
	hasLine(t, page, "- [own-find]("+baseURL+":bucket/own-find) (lang): 4 cases, found by Doppelgopher, [#77](https://github.com/gnolang/gno/issues/77). Found by the tool")
	hasLine(t, page, "- [slice-cap]("+baseURL+":bucket/slice-cap) (lang): 3 cases, known, [#4242](https://github.com/gnolang/gno/issues/4242). Append growth differs")
}

func TestOwnFindsAreSeparateFromKnownIssues(cur realm, t *testing.T) {
	seed(cur)
	release := Render("release/v1.8.1")
	hasLine(t, release, "- [own-find]("+baseURL+":bucket/own-find) (4 cases): found by Doppelgopher, [#77](https://github.com/gnolang/gno/issues/77). Found by the tool")
	hasLine(t, release, "- [slice-cap]("+baseURL+":bucket/slice-cap) (3 cases): known, [#4242](https://github.com/gnolang/gno/issues/4242). Append growth differs")
	bucket := Render("bucket/own-find")
	hasLine(t, bucket, "Verdict: found by Doppelgopher")
	hasLine(t, bucket, "Issue: [#77](https://github.com/gnolang/gno/issues/77)")
	hasLine(t, Render("bucket/slice-cap"), "Verdict: known")
}

func TestOnlyAKnownIssueCanBeFound(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "known", func() { SetBucket(cross(cur), "a", "T", "new", 0, true, "", "", "") })
	uassert.AbortsContains(t, cur, "known", func() { SetBucket(cross(cur), "a", "T", "intended", 0, true, "", "", "") })
	SetBucket(cross(cur), "a", "T", "known", 5, true, "", "", "")
	uassert.True(t, catalogueEntry("a").Found)
}

func TestNoTableHasMoreThanFourColumns(cur realm, t *testing.T) {
	seed(cur)
	pages := []string{"", "releases", "differences", "about", "release/v1.8.1", "release/v1.7.1", "bucket/slice-cap", "bucket/own-find", "runner/" + alice.String(), "runner/" + bob.String()}
	for _, p := range pages {
		for _, line := range strings.Split(Render(p), "\n") {
			if strings.HasPrefix(line, "|") {
				uassert.True(t, strings.Count(line, "|") <= 5, p+": "+line)
			}
		}
	}
}

func TestEveryPageFillsTheContentsSidebar(cur realm, t *testing.T) {
	seed(cur)
	for p, min := range map[string]int{"": 3, "about": 3, "releases": 2, "release/v1.8.1": 2, "bucket/slice-cap": 2, "bucket/zero-day": 1, "runner/" + bob.String(): 1} {
		count := 0
		for _, line := range strings.Split(Render(p), "\n") {
			if strings.HasPrefix(line, "## ") || strings.HasPrefix(line, "### ") {
				count++
			}
		}
		uassert.True(t, count >= min, "headings on "+p)
	}
}

func TestCommitsAreShortAndLinkedToGno(cur realm, t *testing.T) {
	seed(cur)
	for _, p := range []string{"", "releases", "release/v1.8.1", "runner/" + alice.String()} {
		page := Render(p)
		uassert.True(t, strings.Contains(page, "[22222222]("+commitURLOf(commit2)+")") || p == "runner/"+alice.String(), p)
		uassert.Equal(t, strings.Count(page, commit2), strings.Count(page, commitURLOf(commit2)), p+": a full hash outside a link")
	}
	uassert.True(t, strings.Contains(Render("runner/"+alice.String()), "commit [22222222]("+commitURLOf(commit2)+")"))
}

func TestReleasesAreOldestFirstWithMasterLastOnEveryPage(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, ref := range []string{"master", "v1.8.1", "v1.7.0", "v1.10.0", "v1.8.0"} {
		Submit(cross(cur), "lang", ref, commit, "", 1, 10, "x:1")
	}
	want := []string{"v1.7.0", "v1.8.0", "v1.8.1", "v1.10.0", "master"}
	uassert.Equal(t, strings.Join(want, ","), strings.Join(orderedRefs(), ","))
	home, bucket := Render("releases"), Render("bucket/x")
	chart := decodeChart(t, bucket)
	prevHome, prevBucket, prevChart := -1, -1, -1
	for _, ref := range want {
		h := strings.Index(home, "### ["+ref+"]")
		b := strings.Index(bucket, "| ["+ref+"]")
		c := strings.Index(chart, ">"+ref+"</text>")
		uassert.True(t, h > prevHome && b > prevBucket && c > prevChart, ref)
		prevHome, prevBucket, prevChart = h, b, c
	}
}

func TestChartLabelsStayInsideTheImage(cur realm, t *testing.T) {
	labels := []string{"master", "v1.7.0", "v1.8.1"}
	svg := chartSVG("x", labels, []int{101, 101, 101})
	rest := svg
	for {
		at := strings.Index(rest, "<text class=\"tx\" x=\"")
		if at < 0 {
			break
		}
		rest = rest[at+len("<text class=\"tx\" x=\""):]
		x, err := strconv.Atoi(rest[:strings.Index(rest, "\"")])
		uassert.NoError(t, err)
		label := rest[strings.Index(rest, ">")+1 : strings.Index(rest, "</text>")]
		uassert.True(t, x+4*len(label) <= chartW, "right edge: "+label)
		if !strings.Contains(rest[:strings.Index(rest, ">")], "end") {
			uassert.True(t, x-4*len(label) >= chartLeft-6, "left edge: "+label)
		}
	}
}

func TestChartTitleDoesNotMeetTheDataLabels(cur realm, t *testing.T) {
	svg := chartSVG("x", []string{"v1", "v2"}, []int{101, 101})
	title := strings.Index(svg, "class=\"tx hd\"")
	uassert.True(t, title >= 0)
	uassert.True(t, chartTop-10 > 26+8, "data labels sit below the title")
	uassert.True(t, strings.Contains(svg, "y=\""+strconv.Itoa(chartTop-10)+"\" text-anchor=\"middle\">101"))
}

func TestChartThinsLabelsWhenCrowded(cur realm, t *testing.T) {
	var labels []string
	var counts []int
	for i := 1; i <= 12; i++ {
		labels = append(labels, "v1."+strconv.Itoa(i)+".0")
		counts = append(counts, i)
	}
	svg := chartSVG("x", labels, counts)
	uassert.True(t, strings.Contains(svg, ">v1.12.0</text>"), "the newest release keeps its label")
	uassert.True(t, strings.Count(svg, ">v1.") < 12, "crowded labels are thinned")
}

func TestLegendFollowsTheCheckTheBucketWasSeenIn(cur realm, t *testing.T) {
	reset()
	deployer = carol
	official = alice
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "lang-one", "L", "new", 0, false, "p", "l", "r")
	SetBucket(cross(cur), "persist-one", "P", "new", 0, false, "p", "not run: it fails", "Op0: error")
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1", commit, "go1", 1, 10, "lang-one:1")
	Submit(cross(cur), "persist", "v1", commit, "", 1, 10, "persist-one:1")
	lang := Render("bucket/lang-one")
	uassert.True(t, strings.Contains(lang, "Left is what Go printed. Right is what Gno printed."))
	uassert.False(t, strings.Contains(lang, "transaction"))
	persist := Render("bucket/persist-one")
	uassert.True(t, strings.Contains(persist, "Left is the run as one transaction. Right is the run with one transaction per operation."))
	uassert.True(t, strings.Contains(persist, "Left says it was not run and Right holds the error."))
	uassert.False(t, strings.Contains(persist, "what Go printed"))
}

func TestLongResultLinesWrapInsteadOfRunningOffTheBox(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	long := "Op0: unexpected unreal object: " + strings.Repeat("type=*gnolang.HeapItemValue oid=abc ", 6)
	SetBucket(cross(cur), "wide", "W", "new", 0, false, "p", "l", long)
	page := Render("bucket/wide")
	rest := page[strings.Index(page, "**Right**"):]
	for _, line := range strings.Split(rest, "\n") {
		uassert.True(t, len(line) <= wrapAt, line)
	}
	uassert.Equal(t, strings.Join(strings.Fields(long), " "), strings.Join(strings.Fields(wrap(long)), " "))
}

func TestHomeWithoutOfficialRunner(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No official runner is set yet."))
}

func TestReleasePageListsBucketsWithVerdictAndIssue(cur realm, t *testing.T) {
	seed(cur)
	page := Render("release/v1.8.1")
	hasLine(t, page, "# Gno release v1.8.1")
	hasLine(t, page, "- Run 3 on "+stamp())
	hasLine(t, page, "- Commit [22222222]("+commitURLOf(commit2)+")")
	hasLine(t, page, "- Seed 3, 100 cases")
	hasLine(t, page, "- Go go1.27.4")
	hasLine(t, page, "- [fresh-bug]("+baseURL+":bucket/fresh-bug) (2 cases): new. Fresh bug")
	hasLine(t, page, "- [map-order]("+baseURL+":bucket/map-order) (5 cases): intended. Map iteration order differs")
	hasLine(t, page, "- [zero-day]("+baseURL+":bucket/zero-day) (1 case): uncatalogued.")
	hasLine(t, page, "No differences found.")
	uassert.False(t, strings.Contains(page, "99"), "other runners must not appear")
	uassert.True(t, strings.Contains(Render("release/v1.9.0"), "No official run for this release."))
}

func TestBucketPageHasExampleAndOfficialOnlyChart(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/slice-cap")
	hasLine(t, page, "# slice-cap")
	hasLine(t, page, "Verdict: known")
	hasLine(t, page, "Issue: [#4242](https://github.com/gnolang/gno/issues/4242)")
	hasLine(t, page, "| [v1.7.1]("+baseURL+":release/v1.7.1) | 10 |")
	hasLine(t, page, "| [v1.8.1]("+baseURL+":release/v1.8.1) | 3 |")
	uassert.False(t, strings.Contains(page, "v1.9.0"), "other runners must not mix into the chart")

	svg := decodeChart(t, page)
	uassert.True(t, strings.HasPrefix(svg, "<svg "))
	uassert.True(t, strings.Contains(svg, "<polyline class=\"ln\" points=\"80,64 424,174\"/>"), svg)
	uassert.True(t, strings.Contains(svg, "prefers-color-scheme:dark"))
	uassert.False(t, strings.Contains(svg, "<script"))
	uassert.False(t, strings.Contains(svg, "href"))
}

func TestBucketExampleFenceOutgrowsBackticks(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/map-order")
	uassert.True(t, strings.Contains(page, "````\n"+snippet+"\n````\n"), "four backticks must fence a snippet holding three")
}

func TestUncataloguedBucketHasChartButNoExample(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/zero-day")
	hasLine(t, page, "This bucket has no catalogue entry yet.")
	uassert.False(t, strings.Contains(page, "## Example"))
	uassert.True(t, strings.Contains(decodeChart(t, page), "<polyline"))
}

func TestRunnerPageListsOnlyThatRunnersRunsNewestFirst(cur realm, t *testing.T) {
	seed(cur)
	page := Render("runner/" + bob.String())
	hasLine(t, page, "- Run 6, "+stamp()+", lang on v1.9.0, commit [01234567]("+commitURLOf(commit)+"), seed 6, 100 cases, 1 bucket")
	hasLine(t, page, "- Run 5, "+stamp()+", lang on v1.8.1, commit [01234567]("+commitURLOf(commit)+"), seed 5, 100 cases, 1 bucket")
	uassert.True(t, strings.Index(page, "- Run 6,") < strings.Index(page, "- Run 5,"))
	uassert.False(t, strings.Contains(page, "- Run 3,"), "another runner's run must not appear")
	uassert.False(t, strings.Contains(page, "official runner"))
	uassert.True(t, strings.Contains(Render("runner/"+alice.String()), "This is the official runner."))
	uassert.True(t, strings.Contains(Render("runner/"+carol.String()), "No runs from this address."))
}

func TestUnknownPagesAreNotFoundAndNeverEchoed(cur realm, t *testing.T) {
	seed(cur)
	for _, p := range []string{"nothing", "release/<script>", "bucket/Bad_Id", "bucket/never-seen", "runner/nope", "releases/0", "releases/9", "releases/x", "differences/9", "about/1"} {
		page := Render(p)
		uassert.True(t, strings.Contains(page, "\n\n# Not found\n"), p)
		uassert.Equal(t, navLinks("-"), strings.Split(page, "\n")[0], p)
		uassert.True(t, len(strings.Split(page, "\n")) <= 6, p)
		uassert.False(t, strings.Contains(page, "script"), p)
	}
}

func decodeChart(t *testing.T, page string) string {
	t.Helper()
	start := strings.Index(page, "data:image/svg+xml;base64,")
	uassert.True(t, start >= 0, "no chart image")
	start += len("data:image/svg+xml;base64,")
	raw, err := base64.StdEncoding.DecodeString(page[start : start+strings.Index(page[start:], ")")])
	uassert.NoError(t, err)
	return string(raw)
}

func TestOtherRunnerCannotOrderOfficialChart(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), "lang", "v1.9.0", commit, "", 1, 10, "x:1")
	uassert.Equal(t, 0, refOrder.Size())
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.8.1", commit, "", 1, 10, "x:1")
	Submit(cross(cur), "lang", "v1.9.0", commit, "", 1, 10, "x:2")
	page := Render("bucket/x")
	uassert.True(t, strings.Index(page, "| [v1.8.1]") < strings.Index(page, "| [v1.9.0]"), page)
}

func TestSetOfficialIndexesItsEarlierRuns(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.8.1", commit, "", 1, 10, "x:1")
	uassert.Equal(t, 0, refOrder.Size())
	testing.SetRealm(testing.NewUserRealm(carol))
	SetOfficial(cross(cur), alice)
	uassert.Equal(t, 1, refOrder.Size())
	uassert.True(t, strings.Contains(Render("releases"), "### [v1.8.1]"))
}

// The gate runs this package at a second path too, so a link hard-coded to
// one path fails there.
func TestEveryLinkUsesTheDeployedPath(cur realm, t *testing.T) {
	seed(cur)
	uassert.Equal(t, ownBase(cross(cur)), baseURL)
	pages := []string{"", "releases", "differences", "about", "release/v1.8.1", "bucket/slice-cap", "bucket/zero-day", "runner/" + alice.String(), "nope"}
	links := 0
	for _, p := range pages {
		rest := Render(p)
		for {
			at := strings.Index(rest, "](")
			if at < 0 {
				break
			}
			rest = rest[at+2:]
			target := rest[:strings.Index(rest, ")")]
			if !strings.HasPrefix(target, "https://github.com/") && !strings.HasPrefix(target, "data:image/svg+xml;base64,") {
				uassert.True(t, strings.HasPrefix(target, baseURL), p+": "+target)
			}
			links++
		}
	}
	uassert.True(t, links > 20, "too few links checked")
}

func TestBucketPageShowsBothExampleOutputs(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/slice-cap")
	uassert.True(t, strings.Contains(page, "**Program**\n\n```\nprog\n```\n"), page)
	uassert.True(t, strings.Contains(page, "**Left**\n\n```\ncap=4\n```\n"), page)
	uassert.True(t, strings.Contains(page, "**Right**\n\n```\ncap=8\n```\n"), page)
}

func TestBucketPageOmitsIssueLineWithoutIssue(cur realm, t *testing.T) {
	seed(cur)
	uassert.False(t, strings.Contains(Render("bucket/fresh-bug"), "Issue:"))
	uassert.False(t, strings.Contains(Render("bucket/fresh-bug"), "issues/0"))
}

func TestReleasePageOmitsGoVersionForPersist(cur realm, t *testing.T) {
	seed(cur)
	page := Render("release/v1.8.1")
	hasLine(t, page, "- Seed 4, 50 cases")
	uassert.False(t, strings.Contains(page, "- Go go1.27.4\n\n## persist"))
}

func TestRunnerPageShowsFiftyNewestRuns(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(bob))
	for i := 1; i <= 51; i++ {
		Submit(cross(cur), "lang", "v1", commit, "", 1, 10, "")
	}
	page := Render("runner/" + bob.String())
	uassert.Equal(t, 50, strings.Count(page, "- Run "))
	uassert.True(t, strings.Contains(page, "- Run 51, "))
	uassert.True(t, strings.Contains(page, "- Run 2, "))
	uassert.False(t, strings.Contains(page, "- Run 1, "))
}

func TestChartShowsTwelveNewestReleases(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 1; i <= 13; i++ {
		Submit(cross(cur), "lang", "r"+padID(i), commit, "", 1, 10, "x:1")
	}
	page := Render("bucket/x")
	uassert.Equal(t, 12, strings.Count(page, "| [r00"))
	uassert.False(t, strings.Contains(page, "r0000000001"))
	uassert.True(t, strings.Contains(page, "r0000000013"))
	uassert.Equal(t, 12, strings.Count(decodeChart(t, page), "<circle"))
}

func TestOldUncataloguedBucketStillHasAPage(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "r0", commit, "", 1, 10, "old-bug:1")
	for i := 1; i <= 12; i++ {
		Submit(cross(cur), "lang", "r"+padID(i), commit, "", 1, 10, "")
	}
	uassert.True(t, strings.Contains(Render("release/r0"), "bucket/old-bug"))
	page := Render("bucket/old-bug")
	hasLine(t, page, "# old-bug")
	hasLine(t, page, "This bucket has no catalogue entry yet.")
	hasLine(t, page, "| [r0000000012]("+baseURL+":release/r0000000012) | 0 |")
	uassert.Equal(t, 12, strings.Count(page, "| [r00"))
}

func TestUncataloguedBucketPageHasCountsPerRelease(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/zero-day")
	hasLine(t, page, "# zero-day")
	hasLine(t, page, "| [v1.7.1]("+baseURL+":release/v1.7.1) | 0 |")
	hasLine(t, page, "| [v1.8.1]("+baseURL+":release/v1.8.1) | 1 |")
}

const lineBudget = 40

// navLinks spells the expected navigation out, so the test does not reuse nav.
func navLinks(current string) string {
	names := []string{"Overview", "Releases", "Differences", "About"}
	urls := []string{baseURL, baseURL + ":releases", baseURL + ":differences", baseURL + ":about"}
	paths := []string{"", "releases", "differences", "about"}
	parts := []string{}
	for i, n := range names {
		if paths[i] == current {
			parts = append(parts, "**"+n+"**")
		} else {
			parts = append(parts, "["+n+"]("+urls[i]+")")
		}
	}
	return strings.Join(parts, " | ")
}

// seedMany is a board with thirteen releases of both checks, so every view has real length.
func seedMany(cur realm, buckets int) {
	reset()
	deployer = carol
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	ids := ""
	for i := 0; i < buckets; i++ {
		ids += "bucket-" + padID(i)[8:] + ":" + strconv.Itoa(i+1) + ";"
	}
	ids = strings.TrimSuffix(ids, ";")
	for i := 1; i <= 13; i++ {
		ref := "v1." + strconv.Itoa(i) + ".0"
		Submit(cross(cur), "lang", ref, commit, "go1.27.4", int64(i), 1000, ids)
		Submit(cross(cur), "persist", ref, commit2, "", int64(i), 500, "map-order:5")
	}
	Submit(cross(cur), "lang", "master", commit2, "go1.27.4", 99, 1000, ids)
}

func TestEveryViewStartsWithNavLinkingTheOthers(cur realm, t *testing.T) {
	seed(cur)
	for _, p := range []string{"", "releases", "differences", "about"} {
		first := strings.Split(Render(p), "\n")[0]
		uassert.Equal(t, navLinks(p), first, p)
		uassert.False(t, strings.Contains(first, "]("+baseURL+")") && p == "", "the current view must not be linked: "+p)
	}
	for _, p := range []string{"release/v1.8.1", "bucket/slice-cap", "runner/" + alice.String()} {
		uassert.Equal(t, navLinks("-"), strings.Split(Render(p), "\n")[0], p)
	}
}

func TestNoViewExceedsTheLineBudget(cur realm, t *testing.T) {
	for _, buckets := range []int{4, 12} {
		seedMany(cur, buckets)
		for _, p := range []string{"", "about", "releases", "releases/2", "releases/3", "differences", "release/v1.13.0"} {
			n := len(strings.Split(Render(p), "\n"))
			uassert.True(t, n <= lineBudget, p+": "+strconv.Itoa(n)+" lines")
		}
	}
	seed(cur)
	for _, p := range []string{"", "about", "releases", "differences"} {
		uassert.True(t, len(strings.Split(Render(p), "\n")) <= lineBudget, p)
	}
}

func TestLongListsPageAndKeepEveryEntryReachable(cur realm, t *testing.T) {
	seedMany(cur, 60)
	seen := 0
	for page := 1; page <= 3; page++ {
		out := Render("differences/" + strconv.Itoa(page))
		uassert.True(t, len(strings.Split(out, "\n")) <= lineBudget, "differences page "+strconv.Itoa(page))
		seen += strings.Count(out, "\n- [bucket-")
	}
	uassert.Equal(t, 60, seen)
	uassert.True(t, strings.Contains(Render("differences"), "[Older]("+baseURL+":differences/2)"))
	uassert.False(t, strings.Contains(Render("differences/3"), "[Older]"))
	uassert.True(t, strings.Contains(Render("differences/3"), "[Newer]("+baseURL+":differences/2)"))

	count := 0
	for page := 1; page <= 3; page++ {
		count += strings.Count(Render("releases/"+strconv.Itoa(page)), "\n### [")
	}
	uassert.Equal(t, 14, count)
	uassert.True(t, strings.Contains(Render("releases"), "### [master]"))
	uassert.True(t, strings.Contains(Render("releases"), "[Older]("+baseURL+":releases/2)"))
}

func TestViewsWithoutOfficialRunnerStayShort(cur realm, t *testing.T) {
	reset()
	for _, p := range []string{"releases", "differences"} {
		page := Render(p)
		uassert.Equal(t, navLinks(p), strings.Split(page, "\n")[0])
		uassert.True(t, strings.Contains(page, "No official runner is set yet."), p)
	}
}
