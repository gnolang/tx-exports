package doppelgopher

import (
	"encoding/base64"
	"strconv"
	"strings"
	"testing"
	"time"
	"unicode/utf8"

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
	hasLine(t, page, "- [v1.8.1]("+baseURL+":release/v1.8.1): lang 5 buckets (1 new), persist 0 buckets (0 new)")
	hasLine(t, page, "- [v1.7.1]("+baseURL+":release/v1.7.1): lang 2 buckets (0 new)")
	uassert.False(t, strings.Contains(page, "v1.9.0"), "a release with only other runners must not appear")
}

func TestOverviewShowsTheLatestRunOfEachCheck(cur realm, t *testing.T) {
	seed(cur)
	page := Render("")
	hasLine(t, page, "- **lang** on [v1.8.1]("+baseURL+":release/v1.8.1): 100 cases, 5 buckets: 1 new, 1 found, 1 known, 1 intended, 1 uncatalogued.")
	hasLine(t, page, "- **persist** on [v1.8.1]("+baseURL+":release/v1.8.1): 50 cases, 0 buckets: 0 new, 0 found, 0 known, 0 intended, 0 uncatalogued.")
	uassert.False(t, strings.Contains(page, "v1.7.1"), "only the newest run of each check")
	uassert.True(t, strings.Contains(page, "[About]("+baseURL+":about)"))
}

func TestAboutExplainsTheBoard(cur realm, t *testing.T) {
	seed(cur)
	page := Render("about")
	for _, want := range []string{
		"[github.com/Aureliolo/doppelgopher](https://github.com/Aureliolo/doppelgopher)",
		"- **lang** runs random programs",
		"- **persist** runs random realms",
		"A **bucket** groups differing cases by one cause.",
		"**new** (on no list)", "**found** (issue filed from this tool)", "**known** (issue filed by others)",
		"**intended** (documented by Gno)", "**uncatalogued**",
		"Only the official runner's runs count: [" + alice.String() + "](" + baseURL + ":runner/" + alice.String() + ").",
	} {
		uassert.True(t, strings.Contains(page, want), "intro lacks: "+want)
	}
}

func TestOverviewSaysRunsAreNightlyAndShowsTheLatestRunDate(cur realm, t *testing.T) {
	seed(cur)
	page := Render("")
	uassert.True(t, strings.Contains(page, "submits a run every night"))
	uassert.True(t, strings.Contains(page, "The latest official run is from "+stamp()+"."))
	uassert.True(t, strings.Contains(Render("release/v1.8.1"), ": run 3 on "+stamp()))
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
	Submit(cross(cur), "lang", "v2", commit, "", 1, 10, "")
	uassert.True(t, strings.Contains(Render(""), "10 cases, 0 buckets"))
	uassert.True(t, strings.Contains(plural(1, "bucket"), "1 bucket") && !strings.Contains(plural(1, "bucket"), "buckets"))
}

func TestDifferencesListsTheNewestRelease(cur realm, t *testing.T) {
	seed(cur)
	page := Render("differences")
	hasLine(t, page, "# Differences on v1.8.1")
	hasLine(t, page, "- [own-find]("+baseURL+":bucket/own-find) (lang): 4 cases, found by Doppelgopher, [#77](https://github.com/gnolang/gno/issues/77).")
	hasLine(t, page, "- [slice-cap]("+baseURL+":bucket/slice-cap) (lang): 3 cases, known, [#4242](https://github.com/gnolang/gno/issues/4242).")
}

func TestOwnFindsAreSeparateFromKnownIssues(cur realm, t *testing.T) {
	seed(cur)
	hasLine(t, Render("release/v1.8.1/2"), "- [own-find]("+baseURL+":bucket/own-find) (lang): 4 cases, found by Doppelgopher, [#77](https://github.com/gnolang/gno/issues/77).")
	hasLine(t, Render("release/v1.8.1/2"), "- [slice-cap]("+baseURL+":bucket/slice-cap) (lang): 3 cases, known, [#4242](https://github.com/gnolang/gno/issues/4242).")
	bucket := Render("bucket/own-find")
	hasLine(t, bucket, "Verdict: found by Doppelgopher, [#77](https://github.com/gnolang/gno/issues/77)")
	hasLine(t, Render("bucket/slice-cap"), "Verdict: known, [#4242](https://github.com/gnolang/gno/issues/4242)")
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
	pages := []string{"", "releases", "differences", "about", "release/v1.8.1", "release/v1.7.1", "bucket/slice-cap", "bucket/slice-cap/releases", "bucket/own-find", "runner/" + alice.String(), "runner/" + bob.String()}
	for _, p := range pages {
		for _, line := range strings.Split(Render(p), "\n") {
			if strings.HasPrefix(line, "|") {
				uassert.True(t, strings.Count(line, "|") <= 5, p+": "+line)
			}
		}
	}
}

func TestCommitsAreShortAndLinkedToGno(cur realm, t *testing.T) {
	seed(cur)
	for _, p := range []string{"release/v1.8.1", "runner/" + alice.String()} {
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
	home, bucket := Render("releases"), Render("bucket/x/releases")
	chart := decodeChart(t, Render("bucket/x/chart"))
	prevHome, prevBucket, prevChart := -1, -1, -1
	for _, ref := range want {
		h := strings.Index(home, "- ["+ref+"]")
		b := strings.Index(bucket, "- ["+ref+"]")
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
	uassert.True(t, strings.Contains(persist, "Left is the run as one transaction or as one crossing call. Right is the run with one transaction per operation."))
	uassert.True(t, strings.Contains(persist, "Left says it was not run and Right holds the error."))
	uassert.False(t, strings.Contains(persist, "what Go printed"))
}

func TestLongResultLinesWrapInsteadOfRunningOffTheBox(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	long := "Op0: unexpected unreal object: " + strings.Repeat("type=*gnolang.HeapItemValue oid=abc ", 6)
	SetBucket(cross(cur), "wide", "W", "new", 0, false, "p", "l", long)
	for page := 1; page <= 3; page++ {
		out := Render("bucket/wide/example/" + strconv.Itoa(page))
		for _, line := range strings.Split(out[strings.Index(out, "```"):], "\n") {
			uassert.True(t, len(line) <= wrapAt, line)
		}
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
	hasLine(t, page, "- lang: run 3 on "+stamp()+", commit [22222222]("+commitURLOf(commit2)+"), seed 3, 100 cases, go1.27.4")
	hasLine(t, page, "- [fresh-bug]("+baseURL+":bucket/fresh-bug) (lang): 2 cases, new.")
	hasLine(t, page, "- [map-order]("+baseURL+":bucket/map-order) (lang): 5 cases, intended.")
	hasLine(t, page, "Page 1 of 3. [Next]("+baseURL+":release/v1.8.1/2)")
	hasLine(t, Render("release/v1.8.1/3"), "- [zero-day]("+baseURL+":bucket/zero-day) (lang): 1 case, uncatalogued.")
	uassert.True(t, strings.Contains(Render("release/v1.8.1/3"), "[Previous]("+baseURL+":release/v1.8.1/2)"))
	uassert.True(t, strings.Contains(Render("release/v1.8.1/4"), "# Not found"))
	uassert.False(t, strings.Contains(page, "99"), "other runners must not appear")
	uassert.True(t, strings.Contains(Render("release/v1.9.0"), "No official run for this release."))
}

func TestBucketSummaryHasTitleVerdictAndTabs(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/slice-cap")
	uassert.Equal(t, navLinks("-"), strings.Split(page, "\n")[0])
	hasLine(t, page, bucketTabLinks("slice-cap", "Summary"))
	hasLine(t, page, "# slice-cap")
	hasLine(t, page, "**Append growth differs**")
	hasLine(t, page, "Verdict: known, [#4242](https://github.com/gnolang/gno/issues/4242)")
	hasLine(t, page, "Left is what Go printed. Right is what Gno printed. Lines starting with @ are the checked results.")
	uassert.False(t, strings.Contains(page, "cap=4"), "the example is on its own view")
	uassert.False(t, strings.Contains(page, "data:image"), "the chart is on its own view")
	uassert.True(t, strings.Contains(Render("bucket/slice-cap/example"), bucketTabLinks("slice-cap", "Example")))
	uassert.True(t, strings.Contains(Render("bucket/slice-cap/chart"), bucketTabLinks("slice-cap", "Chart")))
	uassert.True(t, strings.Contains(Render("bucket/slice-cap/releases"), bucketTabLinks("slice-cap", "Releases")))
}

// bucketTabLinks spells the tab line out, so the test does not reuse bucketTabs.
func bucketTabLinks(id, current string) string {
	base := baseURL + ":bucket/" + id
	urls := map[string]string{"Summary": base, "Example": base + "/example", "Chart": base + "/chart", "Releases": base + "/releases"}
	var parts []string
	for _, n := range []string{"Summary", "Example", "Chart", "Releases"} {
		if n == current {
			parts = append(parts, "**"+n+"**")
		} else {
			parts = append(parts, "["+n+"]("+urls[n]+")")
		}
	}
	return strings.Join(parts, " | ")
}

func TestBucketChartIsOfficialOnly(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/slice-cap/chart")
	uassert.False(t, strings.Contains(page, "v1.9.0"), "other runners must not mix into the chart")
	svg := decodeChart(t, page)
	uassert.True(t, strings.HasPrefix(svg, "<svg "))
	uassert.True(t, strings.Contains(svg, "<polyline class=\"ln\" points=\"80,"+strconv.Itoa(chartTop)+" 424,"), svg)
	uassert.True(t, strings.Contains(svg, "prefers-color-scheme:dark"))
	uassert.False(t, strings.Contains(svg, "<script"))
	uassert.False(t, strings.Contains(svg, "href"))
}

func TestBucketReleasesListsOfficialCountsOnly(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/slice-cap/releases")
	hasLine(t, page, "- ["+"v1.7.1]("+baseURL+":release/v1.7.1): 10 cases")
	hasLine(t, page, "- [v1.8.1]("+baseURL+":release/v1.8.1): 3 cases")
	uassert.False(t, strings.Contains(page, "v1.9.0"), "other runners must not mix into the list")
}

func TestBucketExampleFenceOutgrowsBackticks(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/map-order/example")
	uassert.True(t, strings.Contains(page, "````\n"+snippet+"\n````\n"), "four backticks must fence a snippet holding three")
}

func TestUncataloguedBucketHasChartAndReleasesButNoExample(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/zero-day")
	hasLine(t, page, "This bucket has no catalogue entry yet.")
	uassert.False(t, strings.Contains(page, "Example"), "no Example tab without an example")
	uassert.True(t, strings.Contains(Render("bucket/zero-day/example"), "# Not found"))
	uassert.True(t, strings.Contains(decodeChart(t, Render("bucket/zero-day/chart")), "<polyline"))
}

func TestRunnerPageListsOnlyThatRunnersRunsNewestFirst(cur realm, t *testing.T) {
	seed(cur)
	page := Render("runner/" + bob.String())
	hasLine(t, page, "# Runner")
	hasLine(t, page, "`"+bob.String()+"`")
	hasLine(t, page, "- Run 6, "+stamp()+", lang on v1.9.0, commit [01234567]("+commitURLOf(commit)+"), seed 6, 100 cases, 1 bucket")
	hasLine(t, page, "- Run 5, "+stamp()+", lang on v1.8.1, commit [01234567]("+commitURLOf(commit)+"), seed 5, 100 cases, 1 bucket")
	uassert.True(t, strings.Index(page, "- Run 6,") < strings.Index(page, "- Run 5,"))
	uassert.False(t, strings.Contains(page, "- Run 3,"), "another runner's run must not appear")
	uassert.False(t, strings.Contains(page, "official runner"))
	hasLine(t, Render("runner/"+alice.String()), "`"+alice.String()+"` is the official runner.")
	uassert.True(t, strings.Contains(Render("runner/"+carol.String()), "No runs from this address."))
}

func TestUnknownPagesAreNotFoundAndNeverEchoed(cur realm, t *testing.T) {
	seed(cur)
	for _, p := range []string{"nothing", "release/<script>", "bucket/Bad_Id", "bucket/never-seen", "runner/nope", "releases/0", "releases/9", "releases/x", "differences/9", "about/1",
		"bucket/slice-cap/nothing", "bucket/slice-cap/chart/2", "bucket/slice-cap/example/0", "bucket/slice-cap/example/9", "bucket/slice-cap/releases/9", "bucket/slice-cap/releases/2/3",
		"bucket/slice-cap/2", "bucket/never-seen/chart", "runner/" + alice.String() + "/9", "runner/" + alice.String() + "/0", "runner/nope/2"} {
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
	page := Render("bucket/x/releases")
	uassert.True(t, strings.Index(page, "- [v1.8.1]") < strings.Index(page, "- [v1.9.0]"), page)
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
	uassert.True(t, strings.Contains(Render("releases"), "- [v1.8.1]"))
}

// The gate runs this package at a second path too, so a link hard-coded to
// one path fails there.
func TestEveryLinkUsesTheDeployedPath(cur realm, t *testing.T) {
	seed(cur)
	uassert.Equal(t, ownBase(cross(cur)), baseURL)
	pages := []string{"", "releases", "differences", "about", "release/v1.8.1", "bucket/slice-cap", "bucket/slice-cap/example", "bucket/slice-cap/example/2", "bucket/slice-cap/chart", "bucket/slice-cap/releases",
		"bucket/zero-day", "bucket/zero-day/releases", "runner/" + alice.String(), "runner/" + alice.String() + "/2", "nope"}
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

func TestExampleShowsProgramLeftAndRightOnePageEach(cur realm, t *testing.T) {
	seed(cur)
	next := "[Next](" + baseURL + ":bucket/slice-cap/example/2)"
	uassert.True(t, strings.Contains(Render("bucket/slice-cap/example"), "**Program**. Page 1 of 3. "+next+"\n\n```\nprog\n```\n"))
	uassert.True(t, strings.Contains(Render("bucket/slice-cap/example/2"), "**Left**. Page 2 of 3. [Previous]("+baseURL+":bucket/slice-cap/example/1) [Next]("+baseURL+":bucket/slice-cap/example/3)\n\n```\ncap=4\n```\n"))
	right := Render("bucket/slice-cap/example/3")
	uassert.True(t, strings.Contains(right, "**Right**. Page 3 of 3. [Previous]("+baseURL+":bucket/slice-cap/example/2)\n\n```\ncap=8\n```\n"))
	uassert.False(t, strings.Contains(right, "[Next]"))
	uassert.True(t, strings.Contains(Render("bucket/slice-cap/example/4"), "# Not found"))
}

func TestLongExampleIsCutIntoPagesThatKeepEveryLine(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	var prog []string
	for i := 1; i <= 2*exampleLinesPerPage+1; i++ {
		prog = append(prog, "line"+strconv.Itoa(i))
	}
	SetBucket(cross(cur), "long", "L", "new", 0, false, strings.Join(prog, "\n"), "l", "r")
	hasLine(t, Render("bucket/long/example"), "**Program** (lines 1 to "+strconv.Itoa(exampleLinesPerPage)+" of "+strconv.Itoa(len(prog))+"). Page 1 of 5. [Next]("+baseURL+":bucket/long/example/2)")
	seen := 0
	for page := 1; page <= 3; page++ {
		seen += strings.Count(Render("bucket/long/example/"+strconv.Itoa(page)), "\nline")
	}
	uassert.Equal(t, len(prog), seen)
	hasLine(t, Render("bucket/long/example/3"), "**Program** (lines "+strconv.Itoa(2*exampleLinesPerPage+1)+" to "+strconv.Itoa(len(prog))+" of "+strconv.Itoa(len(prog))+"). Page 3 of 5. [Previous]("+baseURL+":bucket/long/example/2) [Next]("+baseURL+":bucket/long/example/4)")
	uassert.True(t, strings.Contains(Render("bucket/long/example/4"), "**Left**"))
}

func TestBucketPageOmitsIssueLineWithoutIssue(cur realm, t *testing.T) {
	seed(cur)
	hasLine(t, Render("bucket/fresh-bug"), "Verdict: new")
	uassert.False(t, strings.Contains(Render("bucket/fresh-bug"), "issues/0"))
}

func TestReleasePageOmitsGoVersionForPersist(cur realm, t *testing.T) {
	seed(cur)
	page := Render("release/v1.8.1")
	hasLine(t, page, "- persist: run 4 on "+stamp()+", commit [22222222]("+commitURLOf(commit2)+"), seed 4, 50 cases")
}

func TestRunnerPageShowsFiftyNewestRunsInPages(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(bob))
	for i := 1; i <= 51; i++ {
		Submit(cross(cur), "lang", "v1", commit, "", 1, 10, "")
	}
	last := (50 + runnerRunsPerPage - 1) / runnerRunsPerPage
	base := "runner/" + bob.String()
	total := 0
	for page := 1; page <= last; page++ {
		out := Render(base + "/" + strconv.Itoa(page))
		assertFits(t, base+" page "+strconv.Itoa(page), out)
		total += strings.Count(out, "\n- Run ")
	}
	uassert.Equal(t, 50, total)
	uassert.True(t, strings.Contains(Render(base), "- Run 51, "))
	uassert.True(t, strings.Contains(Render(base+"/"+strconv.Itoa(last)), "- Run 2, "))
	uassert.False(t, strings.Contains(Render(base+"/"+strconv.Itoa(last)), "- Run 1, "))
	uassert.True(t, strings.Contains(Render(base+"/"+strconv.Itoa(last+1)), "# Not found"))
	uassert.True(t, strings.Contains(Render(base), "[Older]("+baseURL+":"+base+"/2)"))
	uassert.False(t, strings.Contains(Render(base), "[Newer]"))
}

func TestChartShowsTwelveNewestReleasesAndTheListPagesAllOfThem(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 1; i <= 13; i++ {
		Submit(cross(cur), "lang", "r"+padID(i), commit, "", 1, 10, "x:1")
	}
	svg := decodeChart(t, Render("bucket/x/chart"))
	uassert.Equal(t, 12, strings.Count(svg, "<circle"))
	first := Render("bucket/x/releases")
	uassert.True(t, strings.Contains(first, "- [r0000000013]"))
	uassert.False(t, strings.Contains(first, "- [r0000000001]"))
	count := 0
	for page := 1; page <= 3; page++ {
		count += strings.Count(Render("bucket/x/releases/"+strconv.Itoa(page)), "\n- [r00")
	}
	uassert.Equal(t, 13, count)
	uassert.True(t, strings.Contains(Render("bucket/x/releases/4"), "# Not found"))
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
	hasLine(t, Render("bucket/old-bug/releases"), "- [r0000000012]("+baseURL+":release/r0000000012): 0 cases")
	uassert.Equal(t, 12, strings.Count(decodeChart(t, Render("bucket/old-bug/chart")), "<circle"))
}

func TestUncataloguedBucketPageHasCountsPerRelease(cur realm, t *testing.T) {
	seed(cur)
	hasLine(t, Render("bucket/zero-day"), "# zero-day")
	page := Render("bucket/zero-day/releases")
	hasLine(t, page, "- [v1.7.1]("+baseURL+":release/v1.7.1): 0 cases")
	hasLine(t, page, "- [v1.8.1]("+baseURL+":release/v1.8.1): 1 case")
}

// A view must fit one screen at 1280x720 under gnoweb's own header and footer, which leave room for
// about a dozen markdown lines and ten rows of text. rowChars is how many characters one row holds there.
const (
	lineBudget = 12
	rowBudget  = 10
	rowChars   = 104
)

// visible is the text a reader sees: link targets and bold marks are dropped.
func visible(line string) string {
	line = strings.ReplaceAll(line, "**", "")
	var b strings.Builder
	inURL := false
	for i := 0; i < len(line); i++ {
		c := line[i]
		switch {
		case inURL:
			inURL = c != ')'
		case c == ']' && i+1 < len(line) && line[i+1] == '(':
			inURL = true
			i++
		case c != '[':
			b.WriteByte(c)
		}
	}
	return b.String()
}

// imageRows is how many rows the chart image takes, a row being about 34 pixels of screen.
const imageRows = (chartH + 33) / 34

// codeLines counts the lines inside code boxes, which take a row each and no blank line around them.
func codeLines(page string) int {
	n, in := 0, false
	for _, line := range strings.Split(page, "\n") {
		switch {
		case strings.HasPrefix(line, "```"):
			in = !in
		case in:
			n++
		}
	}
	return n
}

// rows estimates the rows of text a view takes. A title counts as two, a code box as its lines and one of padding.
func rows(page string) int {
	n, in := 0, false
	for _, line := range strings.Split(page, "\n") {
		switch {
		case strings.HasPrefix(line, "```"):
			if !in {
				n++
			}
			in = !in
			continue
		case in:
			n++
			continue
		case strings.HasPrefix(line, "!["):
			n += imageRows
			continue
		}
		v := visible(line)
		if v == "" {
			continue
		}
		n += (len(v) + rowChars - 1) / rowChars
		if strings.HasPrefix(line, "# ") {
			n++
		}
	}
	return n
}

func assertFits(t *testing.T, name, page string) {
	t.Helper()
	lines := len(strings.Split(page, "\n")) - codeLines(page)
	uassert.True(t, lines <= lineBudget, name+": "+strconv.Itoa(lines)+" lines")
	uassert.True(t, rows(page) <= rowBudget, name+": "+strconv.Itoa(rows(page))+" rows")
}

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
	for _, p := range []string{"release/v1.8.1", "bucket/slice-cap", "bucket/slice-cap/example", "bucket/slice-cap/chart", "bucket/slice-cap/releases", "runner/" + alice.String()} {
		uassert.Equal(t, navLinks("-"), strings.Split(Render(p), "\n")[0], p)
	}
}

// assertEveryPageFits checks base and then base/2, base/3 and so on up to the first page that is not found.
// It returns how many pages there are.
func assertEveryPageFits(t *testing.T, base string) int {
	t.Helper()
	pages := 0
	for page := 1; page <= 200; page++ {
		path := base
		if page > 1 {
			path += "/" + strconv.Itoa(page)
		}
		out := Render(path)
		if strings.Contains(out, "\n# Not found\n") {
			break
		}
		assertFits(t, path, out)
		pages = page
	}
	return pages
}

// seedCatalogued is seedMany with two catalogued buckets whose examples are as long as the realm allows:
// one from the lang check and one from the persist check, whose legend is the longest.
func seedCatalogued(cur realm, buckets int) {
	seedMany(cur, buckets)
	title := strings.Repeat("A title as long as the realm allows ", 4)[:maxTitle]
	var program, result []string
	for i := 0; i < 98; i++ {
		program = append(program, "x := compute("+strconv.Itoa(i)+") // a line of a generated program")
		result = append(result, "Op"+strconv.Itoa(i)+": "+strings.Repeat("unexpected unreal object ", 4))
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "bucket-00", title, "known", 123456, true, strings.Join(program, "\n")[:maxExample], strings.Join(result, "\n")[:maxExample], "r")
	SetBucket(cross(cur), "map-order", title, "new", 0, false, strings.Join(program, "\n")[:maxExample], "l", strings.Join(result, "\n")[:maxExample])
	testing.SetRealm(testing.NewUserRealm(alice))
}

func TestNoViewExceedsTheLineBudget(cur realm, t *testing.T) {
	for _, buckets := range []int{4, 12} {
		seedMany(cur, buckets)
		for _, p := range []string{"", "about", "releases", "releases/2", "releases/3", "differences", "differences/2", "release/v1.13.0", "release/v1.13.0/2", "release/master"} {
			assertFits(t, p, Render(p))
		}
	}
	seed(cur)
	for _, p := range []string{"", "about", "releases", "differences", "release/v1.8.1", "release/v1.8.1/2"} {
		assertFits(t, p, Render(p))
	}
}

func TestEveryBucketViewFitsOneScreenWhateverTheExampleLength(cur realm, t *testing.T) {
	seedCatalogued(cur, 12)
	for _, id := range []string{"bucket-00", "map-order", "bucket-07"} {
		base := "bucket/" + id
		for _, tab := range []string{"", "/chart"} {
			assertFits(t, base+tab, Render(base+tab))
		}
		uassert.True(t, assertEveryPageFits(t, base+"/releases") >= 3, id)
		if id != "bucket-07" {
			uassert.True(t, assertEveryPageFits(t, base+"/example") >= 10, id)
		}
	}
}

func TestEveryRunnerPageFitsOneScreen(cur realm, t *testing.T) {
	seedCatalogued(cur, 12)
	uassert.True(t, assertEveryPageFits(t, "runner/"+alice.String()) >= 8)
}

func TestLongNamesStillTakeOneRowPerListItem(cur realm, t *testing.T) {
	reset()
	deployer = carol
	official = alice
	testing.SetRealm(testing.NewUserRealm(carol))
	id := "unreal-object-after-aliased-save-and-load"
	SetBucket(cross(cur), id, "T", "known", 12345, true, "", "", "")
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "persist", "v1.10.0-rc.1", commit, "", 1, 1000, id+":1000")
	Submit(cross(cur), "lang", "v1.10.0-rc.1", commit, "go1.27.4", 1, 1000, id+":1000")
	for _, p := range []string{"", "releases", "differences"} {
		for _, line := range strings.Split(Render(p), "\n") {
			if strings.HasPrefix(line, "- ") {
				uassert.True(t, len(visible(line)) <= rowChars, p+": "+line)
			}
		}
	}
}

func TestLongListsPageAndKeepEveryEntryReachable(cur realm, t *testing.T) {
	seedMany(cur, 60)
	seen := 0
	last := 60 / differencesPerPage
	for page := 1; page <= last; page++ {
		out := Render("differences/" + strconv.Itoa(page))
		assertFits(t, "differences page "+strconv.Itoa(page), out)
		seen += strings.Count(out, "\n- [bucket-")
	}
	uassert.Equal(t, 60, seen)
	uassert.True(t, strings.Contains(Render("differences"), "[Next]("+baseURL+":differences/2)"))
	uassert.False(t, strings.Contains(Render("differences/"+strconv.Itoa(last)), "[Next]"))
	uassert.True(t, strings.Contains(Render("differences/"+strconv.Itoa(last)), "[Previous]("+baseURL+":differences/"+strconv.Itoa(last-1)+")"))

	count := 0
	for page := 1; page <= 3; page++ {
		count += strings.Count(Render("releases/"+strconv.Itoa(page)), "\n- [")
	}
	uassert.Equal(t, 14, count)
	uassert.True(t, strings.Contains(Render("releases"), "- [master]"))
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

func TestDifferencesPagerDoesNotClaimAnAge(cur realm, t *testing.T) {
	seedMany(cur, 60)
	page := Render("differences/2")
	uassert.False(t, strings.Contains(page, "Newer"))
	uassert.False(t, strings.Contains(page, "Older"))
}

func TestOverviewLatestRunIsTheNewestByTime(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1", 1, 10, "")
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 10, "")
	officialRun("lang", "master").Time = 1
	page := Render("")
	uassert.True(t, strings.Contains(page, "**lang** on [v1.8.1]"), "the newer run leads")
	uassert.False(t, strings.Contains(page, "**lang** on [master]"))
}

func TestOverviewShowsMasterAfterANightlyRunInGlobOrder(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	at := int64(1000000000)
	for _, ref := range []string{"master", "v1.10.0", "v1.7.0", "v1.8.1"} {
		Submit(cross(cur), "lang", ref, commit, "go1", 1, 10, "")
		officialRun("lang", ref).Time = at
		at += 6
	}
	uassert.True(t, strings.Contains(Render(""), "**lang** on [master]"))
	officialRun("lang", "master").Time = 1000000
	uassert.False(t, strings.Contains(Render(""), "**lang** on [master]"), "a stale master run does not lead")
}

func TestWrapKeepsMultiByteCharactersWhole(cur realm, t *testing.T) {
	long := strings.Repeat("é", wrapAt+5)
	out := wrap(long)
	uassert.False(t, strings.Contains(out, "\xef\xbf\xbd"))
	uassert.Equal(t, long, strings.ReplaceAll(out, "\n", ""))
	for _, line := range strings.Split(wrap("a"+strings.Repeat("é", 80)), "\n") {
		uassert.True(t, utf8.ValidString(line), "a line was cut inside a character")
	}
	for _, line := range strings.Split(wrap(strings.Repeat("日本語 ", 30)), "\n") {
		uassert.True(t, len([]rune(line)) <= wrapAt, line)
	}
}

func TestChartLabelsNeverCollideAtAnyCount(cur realm, t *testing.T) {
	for n := 2; n <= chartMax; n++ {
		var labels []string
		var counts []int
		for i := 1; i <= n; i++ {
			labels = append(labels, "v1."+strconv.Itoa(i)+".0")
			counts = append(counts, i)
		}
		svg := chartSVG("x", labels, counts)
		prev := -1000
		for _, part := range strings.Split(svg, "<text class=\"tx\" x=\"")[1:] {
			if !strings.Contains(part, ">v1.") {
				continue
			}
			x, err := strconv.Atoi(part[:strings.Index(part, "\"")])
			uassert.NoError(t, err)
			uassert.True(t, x-prev >= labelGap, "labels collide at "+strconv.Itoa(n))
			prev = x
		}
		uassert.True(t, strings.Contains(svg, ">v1."+strconv.Itoa(n)+".0</text>"), "newest keeps its label")
	}
}
