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
	SetBucket(cross(cur), "map-order", "Map iteration order differs", "intended", 0, false, snippet, "a b", "b a", "")
	SetBucket(cross(cur), "slice-cap", "Append growth differs", "known", 4242, false, "prog", "cap=4", "cap=8", "")
	SetBucket(cross(cur), "fresh-bug", "Fresh bug", "new", 0, false, "prog", "1", "2", "")
	SetBucket(cross(cur), "own-find", "Found by the tool", "known", 77, true, "prog", "1", "2", "")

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
	hasLine(t, page, "- [v1.8.1]("+baseURL+":release/v1.8.1): lang 5 differences (+3, -0), persist 0 differences")
	hasLine(t, page, "- [v1.7.1]("+baseURL+":release/v1.7.1): lang 2 differences")
	uassert.True(t, strings.Index(page, "[v1.8.1]") < strings.Index(page, "[v1.7.1]"), "newest first")
	uassert.True(t, strings.Contains(page, "+n appeared and -n went away since the ref before."))
	uassert.True(t, strings.Contains(page, "+0, -0 means none appeared or went away."))
	uassert.False(t, strings.Contains(page, "bucket"))
	uassert.False(t, strings.Contains(page, "v1.9.0"), "a release with only other runners must not appear")
}

func TestOverviewTableShowsWhereEachDifferenceAppears(cur realm, t *testing.T) {
	seed(cur)
	page := Render("overview/lang")
	hasLine(t, page, "| Difference (seen on) | v1.7.1 | v1.8.1 |")
	hasLine(t, page, "| [Fresh bug]("+baseURL+":bucket/fresh-bug) | no | **yes** |")
	uassert.True(t, strings.Contains(page, "**lang** | [persist]("+baseURL+":overview/persist)"))
	uassert.True(t, strings.Contains(page, "[5 lang differences on v1.8.1]("+baseURL+":differences)"))
	uassert.True(t, strings.Contains(page, "Showing 1 of 5 seen on these releases, changes first."))
	persist := Render("overview/persist")
	uassert.True(t, strings.Contains(persist, "[lang]("+baseURL+":overview/lang) | **persist**"))
	uassert.True(t, strings.Contains(persist, "No differences found."))
	uassert.False(t, strings.Contains(persist, "| Difference |"))
	uassert.False(t, strings.Contains(page, "v1.9.0"), "other runners must not appear")
}

func TestOverviewMarksAnUnrunCheckAndKeepsTheNewestColumns(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 1; i <= overviewColumns+1; i++ {
		ref := "v1." + strconv.Itoa(i) + ".0"
		Submit(cross(cur), "lang", ref, commit, "go1", 1, 10, "x:1")
		if i > 1 {
			Submit(cross(cur), "persist", ref, commit, "", 1, 10, "y:1")
		}
	}
	lang := Render("overview/lang")
	uassert.False(t, strings.Contains(lang, "v1.1.0"), "only the newest columns")
	uassert.True(t, strings.Contains(lang, "| v1.2.0 | v1.3.0 |"))
	persist := Render("overview/persist")
	hasLine(t, persist, "| [y]("+baseURL+":bucket/y) | yes | yes | yes | yes | yes |")
	Submit(cross(cur), "lang", "v9.0.0", commit, "go1", 1, 10, "")
	hasLine(t, Render("overview/persist"), "| [y]("+baseURL+":bucket/y) | yes | yes | yes | yes | not run |")
}

func TestOverviewShowsADifferenceOnlyTheReleaseHasBeforeAnythingSteady(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.9.0", commit, "go1", 1, 10, "a-steady:1;b-steady:1;only-release:1")
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 10, "a-steady:1;b-steady:1")
	page := Render("overview/lang")
	hasLine(t, page, "| [only-release]("+baseURL+":bucket/only-release) | yes | **no** |")
	uassert.Equal(t, overviewRows, strings.Count(page, "\n| ["))
	uassert.False(t, strings.Contains(page, "b-steady"))
	uassert.True(t, strings.Contains(page, "Showing 1 of 3 seen on these releases, changes first."))
}

func TestOverviewAsksItsQuestionAndExplainsTheTwoChecks(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1", 1, 10, "x:1")
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 10, "x:1;y:1")
	lang := Render("overview/lang")
	uassert.True(t, strings.Contains(lang, "**Doppelgopher.** Do master and v1.8.1 show the same differences? No: 2 vs 1, 1 shared."), lang)
	uassert.True(t, strings.Contains(lang, "lang: same code in Go and Gno. persist: one transaction against many."))
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "persist", "v1.8.1", commit, "", 1, 10, "x:1")
	Submit(cross(cur), "persist", "master", commit, "", 1, 10, "x:1")
	uassert.True(t, strings.Contains(Render("overview/persist"), "show the same differences? Yes: 1 on both."))
}

func TestOverviewHeadlineAnswersWhetherMasterAndTheReleaseAgree(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1", 1, 10, "x:1")
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 10, "x:2")
	Submit(cross(cur), "persist", "v1.8.1", commit, "", 1, 10, "")
	Submit(cross(cur), "persist", "master", commit, "", 1, 10, "")
	uassert.True(t, strings.Contains(Render("overview/lang"), "show the same differences? Yes: 1 on both."))
	uassert.True(t, strings.Contains(Render("overview/persist"), "show the same differences? Yes: none on either."))
	Submit(cross(cur), "lang", "master", commit, "go1", 2, 10, "x:2;y:1")
	uassert.True(t, strings.Contains(Render("overview/lang"), "No: 2 vs 1, 1 shared."))
	Submit(cross(cur), "lang", "master", commit, "go1", 3, 10, "z:1")
	uassert.True(t, strings.Contains(Render("overview/lang"), "No: 1 vs 1, 0 shared."))
}

func TestHomeOpensOnTheLangCheck(cur realm, t *testing.T) {
	seed(cur)
	uassert.Equal(t, Render("overview/lang"), Render(""))
	uassert.True(t, strings.Contains(Render(""), "**lang** | [persist]("+baseURL+":overview/persist)"))
	uassert.True(t, strings.Contains(Render("overview/persist"), "[lang]("+baseURL+":overview/lang) | **persist**"))
}

func TestOverviewSaysWhatTheProductDoesAndListsTheGnoBugsItFiled(cur realm, t *testing.T) {
	seed(cur)
	for _, p := range []string{"", "overview/lang", "overview/persist"} {
		page := Render(p)
		table := strings.Index(page, "| Difference")
		if table < 0 {
			table = strings.Index(page, "No differences found.")
		}
		uassert.True(t, strings.Contains(page, "deploys your realm on each Gno release and master, naming the first ref that breaks."), p)
		uassert.True(t, strings.Contains(page, "[releases](https://github.com/Aureliolo/doppelgopher)"), p)
		for _, n := range []string{"6612", "6613", "6614"} {
			uassert.True(t, strings.Contains(page, "[#"+n+"](https://github.com/gnolang/gno/issues/"+n+")"), p+n)
		}
		uassert.True(t, strings.Contains(page, "[#5694](https://github.com/gnolang/gno/issues/5694#issuecomment-7636894117)"), p)
		uassert.True(t, strings.Index(page, "[releases](") < table, p+": the lines sit above the table")
	}
}

func TestOverviewHeadlineWithoutATaggedReleaseOrARun(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 10, "x:1")
	uassert.True(t, strings.Contains(Render("overview/lang"), "Go code shows 1 difference on master."))
	uassert.True(t, strings.Contains(Render("overview/persist"), "No official persist run on master yet."))
	uassert.True(t, strings.Contains(Render("overview/x"), "# Not found"))
}

func TestOverviewTableKeepsToTheRowBudgetAndLinksTheRest(cur realm, t *testing.T) {
	seedMany(cur, 40)
	page := Render("overview/lang")
	uassert.Equal(t, overviewRows, strings.Count(page, "\n| [bucket-"))
	uassert.True(t, strings.Contains(page, "[40 lang differences on master]("+baseURL+":differences)"))
}

func TestAboutExplainsTheBoard(cur realm, t *testing.T) {
	seed(cur)
	page := Render("about")
	for _, want := range []string{
		"[github.com/Aureliolo/doppelgopher](https://github.com/Aureliolo/doppelgopher)",
		"- **lang** runs random programs",
		"- **persist** runs random realms three ways: as one transaction, as one transaction per operation, and as one crossing call, which is one call into another realm.",
		"A **difference** (the tool calls it a bucket) groups differing cases by one cause.",
		"**unreported** (on no list)", "**found** (we filed the issue)", "**known** (others filed it)",
		"**intended** (Gno documents it)",
		"Only the official runner's runs count: [" + alice.String() + "](" + baseURL + ":runner/" + alice.String() + ").",
	} {
		uassert.True(t, strings.Contains(page, want), "intro lacks: "+want)
	}
}

func TestAboutSaysRunsAreNightlyAndShowsTheLatestRunDate(cur realm, t *testing.T) {
	seed(cur)
	page := Render("about")
	uassert.True(t, strings.Contains(page, "submits a run every night"))
	uassert.True(t, strings.Contains(page, "the latest on "+stamp()+"."))
	uassert.True(t, strings.Contains(Render("release/v1.8.1"), "lang: commit ["))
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
	uassert.True(t, strings.Contains(Render("overview/lang"), "Go code shows 0 differences on v2."))
	uassert.True(t, strings.Contains(plural(1, "bucket"), "1 bucket") && !strings.Contains(plural(1, "bucket"), "buckets"))
}

func TestDifferencesListsTheNewestRelease(cur realm, t *testing.T) {
	seed(cur)
	page := Render("differences")
	hasLine(t, page, "Differences on v1.8.1.")
	hasLine(t, page, "- [Found by the tool]("+baseURL+":bucket/own-find) (lang): 4 of 100 cases, found, [#77](https://github.com/gnolang/gno/issues/77).")
	hasLine(t, page, "- [Append growth differs]("+baseURL+":bucket/slice-cap) (lang): 3 of 100 cases, known, [#4242](https://github.com/gnolang/gno/issues/4242).")
	hasLine(t, page, "- [Fresh bug]("+baseURL+":bucket/fresh-bug) (lang): 2 of 100 cases, unreported.")
	hasLine(t, Render("differences/2"), "- [zero-day]("+baseURL+":bucket/zero-day) (lang): 1 of 100 cases, uncatalogued.")
	hasLine(t, page, verdictLegend)
	uassert.True(t, len(verdictLegend) <= rowChars, "the legend takes one row")
}

func TestListsSummariseADifferenceByItsTitleCutAtAWord(cur realm, t *testing.T) {
	reset()
	deployer = carol
	official = alice
	testing.SetRealm(testing.NewUserRealm(carol))
	long := "Unexpected unreal object when one operation passes a fresh aliased object [to] another realm | with a table break"
	SetBucket(cross(cur), "long-title", long, "known", 6613, true, "", "", "", "")
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "persist", "v1.10.0-rc.1", commit, "", 1, 100, "long-title:100")
	page := Render("differences")
	uassert.True(t, strings.Contains(page, "- [Unexpected unreal object when one...]("+baseURL+":bucket/long-title)"), page)
	for _, line := range strings.Split(page, "\n") {
		if strings.HasPrefix(line, "- ") {
			uassert.True(t, len(visible(line)) <= rowChars, "one row: "+line)
		}
	}
	uassert.False(t, strings.Contains(listTitle("x", catalogueEntry("long-title"), listTitleMax), "|"))
}

func TestVerdictNewReadsAsUnreported(cur realm, t *testing.T) {
	seed(cur)
	uassert.True(t, strings.Contains(Render("bucket/fresh-bug"), ". Verdict: unreported\n"))
	uassert.False(t, strings.Contains(Render("differences"), ", new."))
	uassert.True(t, strings.Contains(verdictLegend, "unreported: on no list."))
}

func TestOwnFindsAreSeparateFromKnownIssues(cur realm, t *testing.T) {
	seed(cur)
	hasLine(t, Render("release/v1.8.1/2"), "- [Found by the tool]("+baseURL+":bucket/own-find) (lang): 4 of 100 cases, found, [#77](https://github.com/gnolang/gno/issues/77).")
	hasLine(t, Render("release/v1.8.1/2"), "- [Append growth differs]("+baseURL+":bucket/slice-cap) (lang): 3 of 100 cases, known, [#4242](https://github.com/gnolang/gno/issues/4242).")
	bucket := Render("bucket/own-find")
	uassert.True(t, strings.Contains(bucket, ". Verdict: found by Doppelgopher, [#77](https://github.com/gnolang/gno/issues/77)\n"))
	uassert.True(t, strings.Contains(Render("bucket/slice-cap"), ". Verdict: known, [#4242](https://github.com/gnolang/gno/issues/4242)\n"))
}

func TestOnlyAKnownIssueCanBeFound(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "known", func() { SetBucket(cross(cur), "a", "T", "new", 0, true, "", "", "", "") })
	uassert.AbortsContains(t, cur, "known", func() { SetBucket(cross(cur), "a", "T", "intended", 0, true, "", "", "", "") })
	SetBucket(cross(cur), "a", "T", "known", 5, true, "", "", "", "")
	uassert.True(t, catalogueEntry("a").Found)
}

func TestNoTableHasMoreThanSevenColumns(cur realm, t *testing.T) {
	seed(cur)
	pages := []string{"", "releases", "differences", "about", "overview/lang", "release/v1.8.1", "release/v1.7.1", "bucket/slice-cap", "bucket/slice-cap/releases", "bucket/own-find", "runner/" + alice.String(), "runner/" + bob.String()}
	for _, p := range pages {
		for _, line := range strings.Split(Render(p), "\n") {
			if strings.HasPrefix(line, "|") {
				uassert.True(t, strings.Count(line, "|") <= 8, p+": "+line)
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
	uassert.True(t, strings.Contains(Render("runner/"+alice.String()), " ([22222222]("+commitURLOf(commit2)+"))"))
}

func TestReleasesListsAndBucketReleasesAreNewestFirstAndTheChartOldestFirst(cur realm, t *testing.T) {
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
		uassert.True(t, (prevHome < 0 || h < prevHome) && (prevBucket < 0 || b < prevBucket) && c > prevChart, ref)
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

func TestChartMarksAbsentReleasesWithARingAndNeverDrawsALine(cur realm, t *testing.T) {
	svg := chartSVG("a-very-long-bucket-id-that-would-not-fit-in-the-title", []string{"v1", "v2", "v3"}, []int{5, 0, 3})
	uassert.Equal(t, 2, strings.Count(svg, "<circle class=\"pt\""))
	uassert.Equal(t, 1, strings.Count(svg, "<circle class=\"pt pn\""))
	uassert.False(t, strings.Contains(svg, "<polyline"), "a yes or no value does not change gradually")
	uassert.False(t, strings.Contains(svg, "class=\"tx hd\" x=\"44\" y=\"26\">Present in 2 of 3 releases:"), "the id stays out of the heading")
	uassert.False(t, strings.Contains(svg, "text-anchor=\"middle\">yes"), "no label sits on a dot")
}

func TestChartShowsWhetherTheBucketWasPresentNotACount(cur realm, t *testing.T) {
	svg := chartSVG("x", []string{"v1", "v2", "v3"}, []int{5, 0, 3})
	uassert.True(t, strings.Contains(svg, "Present in 2 of 3 releases<"))
	uassert.True(t, strings.Contains(svg, ">yes</text>") && strings.Contains(svg, ">no</text>"))
	uassert.False(t, strings.Contains(svg, ">5</text>"), "a count of random cases is not plotted")
}

func TestChartNamesEveryReleaseEvenWhenCrowded(cur realm, t *testing.T) {
	var labels []string
	var counts []int
	for i := 1; i <= 12; i++ {
		labels = append(labels, "v1."+strconv.Itoa(i)+".0")
		counts = append(counts, i)
	}
	svg := chartSVG("x", labels, counts)
	uassert.Equal(t, 12, strings.Count(svg, ">v1."), "every release keeps its label")
}

func TestLegendFollowsTheCheckTheBucketWasSeenIn(cur realm, t *testing.T) {
	reset()
	deployer = carol
	official = alice
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "lang-one", "L", "new", 0, false, "p", "l", "r", "")
	SetBucket(cross(cur), "persist-one", "P", "new", 0, false, "p", "not run: it fails", "Op0: error", "")
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1", commit, "go1", 1, 10, "lang-one:1")
	Submit(cross(cur), "persist", "v1", commit, "", 1, 10, "persist-one:1")
	lang := Render("bucket/lang-one")
	uassert.True(t, strings.Contains(lang, "Go is what Go printed. Gno is what Gno printed."))
	uassert.False(t, strings.Contains(lang, "transaction"))
	persist := Render("bucket/persist-one")
	uassert.True(t, strings.Contains(persist, "one tx is one transaction or one crossing call. per op is one transaction each."))
	uassert.True(t, strings.Contains(persist, "one tx is not run and per op holds the error."))
	uassert.False(t, strings.Contains(persist, "what Go printed"))
}

func TestLongLinesWrapAndShowWhereTheyContinue(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	long := "Op0: unexpected unreal object: " + strings.Repeat("type=*gnolang.HeapItemValue oid=abc ", 6)
	SetBucket(cross(cur), "wide", "W", "new", 0, false, "p", "l", long, "")
	out := Render("bucket/wide/example")
	rows := strings.Split(out[strings.Index(out, "```"):], "\n")
	continued := 0
	for _, row := range rows {
		uassert.True(t, len(row) <= markWidth+len(" 1 | ")+wrapAt, row)
		if strings.HasPrefix(row, "right  .. | ") {
			continued++
		}
	}
	uassert.True(t, continued >= 2, "a wrapped line shows .. in place of its number")
	uassert.Equal(t, strings.Join(strings.Fields(long), " "), strings.Join(strings.Fields(wrap(long)), " "))
	hard := Render("bucket/wide/program")
	uassert.False(t, strings.Contains(hard, ".. |"), "a short program has no continuation")
}

func TestHomeWithoutOfficialRunner(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No official runner is set yet."))
}

func TestReleasePageListsBucketsWithVerdictAndIssue(cur realm, t *testing.T) {
	seed(cur)
	page := Render("release/v1.8.1")
	hasLine(t, page, "## Gno release v1.8.1")
	hasLine(t, page, "lang: commit [22222222]("+commitURLOf(commit2)+"), 100 cases, go1.27.4. persist: commit [22222222]("+commitURLOf(commit2)+"), 50 cases.")
	uassert.False(t, strings.Contains(page, "seed"))
	hasLine(t, page, "- [Fresh bug]("+baseURL+":bucket/fresh-bug) (lang): 2 of 100 cases, unreported.")
	hasLine(t, page, "- [Map iteration order differs]("+baseURL+":bucket/map-order) (lang): 5 of 100 cases, intended.")
	hasLine(t, Render("release/v1.8.1/3"), "- [zero-day]("+baseURL+":bucket/zero-day) (lang): 1 of 100 cases, uncatalogued.")
	hasLine(t, page, verdictLegend)
	uassert.True(t, strings.Contains(page, "Page 1 of 3."), "five buckets need three pages")
	uassert.True(t, strings.Contains(Render("release/v1.8.1/4"), "# Not found"))
	uassert.False(t, strings.Contains(page, "99"), "other runners must not appear")
	uassert.True(t, strings.Contains(Render("release/v1.9.0"), "No official run for this release."))
}

func TestBucketSummaryHasTitleVerdictAndTabs(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/slice-cap")
	uassert.Equal(t, navLinks("-"), strings.Split(page, "\n")[0])
	hasLine(t, page, bucketTabLinks("slice-cap", "Summary"))
	hasLine(t, page, verdictLegend)
	uassert.True(t, strings.Contains(page, "**slice-cap**: Append growth differs. Verdict: known"))
	uassert.True(t, strings.Contains(page, ". Verdict: known, [#4242](https://github.com/gnolang/gno/issues/4242)\n"))
	hasLine(t, page, "Go is what Go printed. Gno is what Gno printed. Lines starting with @ are the checked results.")
	uassert.False(t, strings.Contains(page, "cap=4"), "the example is on its own view")
	uassert.False(t, strings.Contains(page, "data:image"), "the chart is on its own view")
	uassert.True(t, strings.Contains(Render("bucket/slice-cap/example"), bucketTabLinks("slice-cap", "Example")))
	uassert.True(t, strings.Contains(Render("bucket/slice-cap/chart"), bucketTabLinks("slice-cap", "Chart")))
	uassert.True(t, strings.Contains(Render("bucket/slice-cap/releases"), bucketTabLinks("slice-cap", "Releases")))
}

// bucketTabLinks spells the tab line out, so the test does not reuse bucketTabs.
func bucketTabLinks(id, current string) string {
	base := baseURL + ":bucket/" + id
	urls := map[string]string{"Summary": base, "Example": base + "/example", "Program": base + "/program", "Chart": base + "/chart", "Releases": base + "/releases"}
	var parts []string
	for _, n := range []string{"Summary", "Example", "Program", "Chart", "Releases"} {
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
	uassert.True(t, strings.Contains(svg, "<circle class=\"pt\" cx=\"80\" cy=\""+strconv.Itoa(chartTop)+"\""), svg)
	uassert.True(t, strings.Contains(svg, "<circle class=\"pt\" cx=\"424\" cy=\""+strconv.Itoa(chartTop)+"\""), svg)
	uassert.True(t, strings.Contains(svg, "prefers-color-scheme:dark"))
	uassert.False(t, strings.Contains(svg, "<script"))
	uassert.False(t, strings.Contains(svg, "href"))
}

func TestBucketReleasesListsOfficialCountsOnly(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/slice-cap/releases")
	hasLine(t, page, "- ["+"v1.7.1]("+baseURL+":release/v1.7.1): 10 of 100 cases")
	hasLine(t, page, "- [v1.8.1]("+baseURL+":release/v1.8.1): 3 of 100 cases")
	uassert.False(t, strings.Contains(page, "v1.9.0"), "other runners must not mix into the list")
}

func TestBucketProgramFenceOutgrowsBackticks(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/map-order/program")
	uassert.True(t, strings.Contains(page, "````\n 1 | package main\n"), "four backticks must fence a snippet holding three")
	uassert.True(t, strings.HasSuffix(page, "println(``` ) }\n````\n"), page)
}

func TestUncataloguedBucketHasChartAndReleasesButNoExample(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/zero-day")
	hasLine(t, page, "This bucket has no catalogue entry yet.")
	uassert.False(t, strings.Contains(page, "Example"), "no Example tab without an example")
	uassert.True(t, strings.Contains(Render("bucket/zero-day/example"), "# Not found"))
	uassert.True(t, strings.Contains(decodeChart(t, Render("bucket/zero-day/chart")), "<circle"))
}

func TestRunnerPageListsOnlyThatRunnersRunsNewestFirst(cur realm, t *testing.T) {
	seed(cur)
	page := Render("runner/" + bob.String())
	hasLine(t, page, "**Runner `"+bob.String()+"`**")
	hasLine(t, page, "- Run 6, "+stamp()+", lang on v1.9.0 ([01234567]("+commitURLOf(commit)+")), 100 cases, 1 difference")
	hasLine(t, page, "- Run 5, "+stamp()+", lang on v1.8.1 ([01234567]("+commitURLOf(commit)+")), 100 cases, 1 difference")
	uassert.True(t, strings.Index(page, "- Run 6,") < strings.Index(page, "- Run 5,"))
	uassert.False(t, strings.Contains(page, "- Run 3,"), "another runner's run must not appear")
	uassert.False(t, strings.Contains(page, "is the official runner"))
	hasLine(t, Render("runner/"+alice.String()), "**Runner `"+alice.String()+"` is the official runner.**")
	uassert.True(t, strings.Contains(Render("runner/"+alice.String()), ", lang on [v1.8.1]("+baseURL+":release/v1.8.1) ("), "an official run links its release")
	uassert.False(t, strings.Contains(page, "]("+baseURL+":release/"), "another runner's release page shows official runs, so it is not linked")
	uassert.True(t, strings.Contains(Render("runner/"+carol.String()), "No runs from this address."))
}

func TestUnknownPagesAreNotFoundAndNeverEchoed(cur realm, t *testing.T) {
	seed(cur)
	for _, p := range []string{"nothing", "release/<script>", "bucket/Bad_Id", "bucket/never-seen", "runner/nope", "releases/0", "releases/9", "releases/x", "differences/9", "about/1",
		"bucket/slice-cap/nothing", "bucket/slice-cap/chart/2", "bucket/slice-cap/example/0", "overview/x", "overview/lang/2", "bucket/slice-cap/program/9", "bucket/never-seen/program", "bucket/slice-cap/example/9", "bucket/slice-cap/releases/9", "bucket/slice-cap/releases/2/3",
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
	uassert.True(t, strings.Index(page, "- [v1.9.0]") < strings.Index(page, "- [v1.8.1]"), page)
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
	pages := []string{"", "releases", "differences", "about", "release/v1.8.1", "bucket/slice-cap", "bucket/slice-cap/example", "bucket/slice-cap/example/2", "bucket/slice-cap/program", "overview/lang", "bucket/slice-cap/chart", "bucket/slice-cap/releases",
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

func TestExampleOpensAtTheFirstDifferingLineWithBothSidesTogether(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	var left, right []string
	for i := 1; i <= 4; i++ {
		left = append(left, "line"+strconv.Itoa(i))
		right = append(right, "line"+strconv.Itoa(i))
	}
	left[2], right[2] = "state=old", "state=new"
	SetBucket(cross(cur), "d", "D", "new", 0, false, "prog", strings.Join(left, "\n"), strings.Join(right, "\n"), "v1.8.1")
	page := Render("bucket/d/example")
	hasLine(t, page, "**Example** from [v1.8.1]("+baseURL+":release/v1.8.1): left and right first differ at line 3.")
	pad := strings.Repeat(" ", markWidth)
	want := "```\n" + pad + " 2 | line2\nleft    3 | state=old\nright   3 | state=new\n" + pad + " 4 | line4\n```\n"
	uassert.True(t, strings.Contains(page, want), page)
	uassert.False(t, strings.Contains(page, "line1\n"), "only a little context before the first difference")
	uassert.False(t, strings.Contains(page, "Page "), "one page needs no pager")
}

func TestExampleWithoutAReleaseOrADifferenceStillShowsBothSides(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/slice-cap/example")
	hasLine(t, page, "**Example**: Go and Gno first differ at line 1.")
	uassert.True(t, strings.Contains(page, "```\nGo      1 | cap=4\nGno     1 | cap=8\n```\n"), page)
}

func TestLongExampleIsCutIntoPagesThatKeepEveryRow(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	var same []string
	for i := 2; i <= 2*exampleRowsPerPage; i++ {
		same = append(same, "line"+strconv.Itoa(i))
	}
	rest := "\n" + strings.Join(same, "\n")
	SetBucket(cross(cur), "long", "L", "new", 0, false, "p", "a"+rest, "b"+rest, "v1")
	pages := (2*exampleRowsPerPage + 1 + exampleRowsPerPage - 1) / exampleRowsPerPage
	hasLine(t, Render("bucket/long/example"), "**Example** from [v1]("+baseURL+":release/v1): left and right first differ at line 1. Page 1 of "+strconv.Itoa(pages)+". [Next]("+baseURL+":bucket/long/example/2)")
	seen := 0
	for page := 1; page <= pages; page++ {
		out := Render("bucket/long/example/" + strconv.Itoa(page))
		seen += strings.Count(out[strings.Index(out, "```"):], "| ")
	}
	uassert.Equal(t, 2*exampleRowsPerPage+1, seen)
	uassert.True(t, strings.Contains(Render("bucket/long/example/2"), "**Example** from [v1]("+baseURL+":release/v1), continued. Page 2 of "))
	uassert.True(t, strings.Contains(Render("bucket/long/example/"+strconv.Itoa(pages+1)), "# Not found"))
}

func TestProgramHasItsOwnTabAndPages(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	var prog []string
	for i := 1; i <= 2*programRowsPerPage+1; i++ {
		prog = append(prog, "line"+strconv.Itoa(i))
	}
	SetBucket(cross(cur), "long", "L", "new", 0, false, strings.Join(prog, "\n"), "l", "r", "")
	hasLine(t, Render("bucket/long/program"), "**Program** Page 1 of 3. [Next]("+baseURL+":bucket/long/program/2)")
	uassert.True(t, strings.Contains(Render("bucket/long/program"), bucketTabLinks("long", "Program")))
	seen := 0
	for page := 1; page <= 3; page++ {
		seen += strings.Count(Render("bucket/long/program/"+strconv.Itoa(page)), "| line")
	}
	uassert.Equal(t, len(prog), seen)
	uassert.True(t, strings.Contains(Render("bucket/long/program/4"), "# Not found"))
	uassert.False(t, strings.Contains(Render("bucket/long/example"), "line1"), "the program is not on the example view")
}

func TestBucketPageOmitsIssueLineWithoutIssue(cur realm, t *testing.T) {
	seed(cur)
	uassert.True(t, strings.Contains(Render("bucket/fresh-bug"), ". Verdict: unreported\n"))
	uassert.False(t, strings.Contains(Render("bucket/fresh-bug"), "issues/0"))
}

func TestReleasePageOmitsGoVersionForPersist(cur realm, t *testing.T) {
	seed(cur)
	page := Render("release/v1.8.1")
	uassert.True(t, strings.Contains(page, "persist: commit [22222222]("+commitURLOf(commit2)+"), 50 cases."), page)
}

func TestRunnerPageShowsFiftyNewestRunsInPages(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(bob))
	for i := 1; i <= 51; i++ {
		Submit(cross(cur), "lang", "v1", commit, "", int64(i), 10, "")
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
	hasLine(t, page, "**old-bug**")
	hasLine(t, page, "This bucket has no catalogue entry yet.")
	hasLine(t, Render("bucket/old-bug/releases"), "- [r0000000012]("+baseURL+":release/r0000000012): absent")
	uassert.Equal(t, 12, strings.Count(decodeChart(t, Render("bucket/old-bug/chart")), "<circle"))
}

func TestUncataloguedBucketPageHasCountsPerRelease(cur realm, t *testing.T) {
	seed(cur)
	hasLine(t, Render("bucket/zero-day"), "**zero-day**")
	page := Render("bucket/zero-day/releases")
	hasLine(t, page, "- [v1.7.1]("+baseURL+":release/v1.7.1): absent")
	hasLine(t, page, "- [v1.8.1]("+baseURL+":release/v1.8.1): 1 of 100 cases")
}

// A view must fit one screen at 1280x720 under gnoweb's own header and footer, measured with the fit check:
// 270 pixels from the nav line down in the model, the browser limit being 276 for the tightest page (a table at the end), a text row being 24, a gap between blocks 12, a table row 41,
// a code box 32 of padding plus 24 a row. rowChars is how many characters one row holds there.
const (
	pixelBudget = 270
	rowChars    = 94
	lineChars   = 104
	h2Chars     = 60 // a heading is set at 24px bold, so a row holds about 60 characters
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

// listItemExtra is the pixels a list item takes beyond its text rows, measured: eight items of the Releases list
// came out 17 over the page when counted as plain rows.
const listItemExtra = 3

// imagePixels is the chart image's height in pixels.
const imagePixels = chartH

// tableRowChars is the width a table row asks for: each cell's text plus about three characters of padding.
// A row wider than rowChars wraps its widest cell onto more lines.
func tableRowChars(line string) int {
	w := 0
	for _, c := range strings.Split(strings.Trim(visible(line), "| "), "|") {
		w += len(strings.TrimSpace(c)) + 3
	}
	return w
}

// pixels estimates the height of a view under gnoweb's styles.
func pixels(page string) int {
	n, code, block := 0, 0, false
	in := false
	for _, line := range strings.Split(page, "\n") {
		switch {
		case strings.HasPrefix(line, "```"):
			if in {
				n += 32 + 24*code + 12
				code = 0
			}
			in = !in
			continue
		case in:
			code++
			continue
		case strings.HasPrefix(line, "!["):
			n += imagePixels + 12
			continue
		case line == "":
			block = false
			continue
		}
		if !block {
			block = true
			n += 12
		}
		if strings.HasPrefix(line, "## ") {
			n += 44 + 32*((len(visible(line))-3-1)/h2Chars)
			continue
		}
		v := visible(line)
		if strings.HasPrefix(line, "|") {
			if !strings.HasPrefix(line, "| ---") {
				n += 41
				if tableRowChars(line) > rowChars {
					n += 24 * ((tableRowChars(line) - 1) / rowChars)
				}
			}
			continue
		}
		n += 24 * ((len(v) + rowChars - 1) / rowChars)
		if strings.HasPrefix(line, "- ") {
			n += listItemExtra
		}
	}
	return n
}

func assertFits(t *testing.T, name, page string) {
	t.Helper()
	uassert.True(t, pixels(page) <= pixelBudget, name+": "+strconv.Itoa(pixels(page))+" pixels")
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
	uassert.Equal(t, navLinks(""), strings.Split(Render("overview/lang"), "\n")[0])
	for _, p := range []string{"", "releases", "differences", "about"} {
		first := strings.Split(Render(p), "\n")[0]
		uassert.Equal(t, navLinks(p), first, p)
		uassert.False(t, strings.Contains(first, "]("+baseURL+")") && p == "", "the current view must not be linked: "+p)
	}
	for _, p := range []string{"release/v1.8.1", "bucket/slice-cap", "bucket/slice-cap/example", "bucket/slice-cap/program", "bucket/slice-cap/chart", "bucket/slice-cap/releases", "runner/" + alice.String()} {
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
	seedCataloguedFrom(cur, buckets, "", "")
}

// seedCataloguedFrom gives the two examples the releases that produced them.
func seedCataloguedFrom(cur realm, buckets int, langRef, persistRef string) {
	seedMany(cur, buckets)
	title := strings.Repeat("A title as long as the realm allows ", 4)[:maxTitle]
	var program, result []string
	for i := 0; i < 98; i++ {
		program = append(program, "x := compute("+strconv.Itoa(i)+") // a line of a generated program")
		result = append(result, "Op"+strconv.Itoa(i)+": "+strings.Repeat("unexpected unreal object ", 4))
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "bucket-00", title, "known", 123456, true, strings.Join(program, "\n")[:maxExample], strings.Join(result, "\n")[:maxExample], "r", langRef)
	SetBucket(cross(cur), "map-order", title, "new", 0, false, strings.Join(program, "\n")[:maxExample], "l", strings.Join(result, "\n")[:maxExample], persistRef)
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
		for _, tab := range []string{"", "/chart", "/program/1"} {
			assertFits(t, base+tab, Render(base+tab))
		}
		uassert.True(t, assertEveryPageFits(t, base+"/releases") >= 2, id)
		if id != "bucket-07" {
			uassert.True(t, assertEveryPageFits(t, base+"/example") >= 3, id)
		}
	}
}

func TestEveryRunnerPageFitsOneScreen(cur realm, t *testing.T) {
	seedCatalogued(cur, 12)
	uassert.True(t, assertEveryPageFits(t, "runner/"+alice.String()) >= 2)
}

func TestLongNamesStillTakeOneRowPerListItem(cur realm, t *testing.T) {
	reset()
	deployer = carol
	official = alice
	testing.SetRealm(testing.NewUserRealm(carol))
	id := "unreal-object-after-aliased-save-and-load"
	SetBucket(cross(cur), id, "Shadowing a predeclared name is rejected", "known", 12345, true, "", "", "", "")
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "persist", "v1.10.0-rc.1", commit, "", 1, 1000, id+":1000")
	Submit(cross(cur), "lang", "v1.10.0-rc.1", commit, "go1.27.4", 1, 1000, id+":1000")
	for _, p := range []string{"", "releases", "differences"} {
		for _, line := range strings.Split(Render(p), "\n") {
			if strings.HasPrefix(line, "- ") {
				uassert.True(t, len(visible(line)) <= lineChars, p+": "+line)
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

func TestChartLabelsAreSpacedAtAnyCount(cur realm, t *testing.T) {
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
			uassert.True(t, x-prev >= 28, "tilted labels collide at "+strconv.Itoa(n))
			prev = x
		}
		uassert.Equal(t, n, strings.Count(svg, ">v1."), "every release keeps its label")
	}
}

func TestOverviewLinkCountsOnlyTheTabsCheck(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.1.0", commit, "go1", 1, 10, "b:1")
	Submit(cross(cur), "persist", "v1.1.0", commit, "", 1, 10, "p:1;q:1;r:1")
	lang := Render("overview/lang")
	uassert.True(t, strings.Contains(lang, "[1 lang difference on v1.1.0]("+baseURL+":differences)"), lang)
	persist := Render("overview/persist")
	uassert.True(t, strings.Contains(persist, "[3 persist differences on v1.1.0]("+baseURL+":differences)"), persist)
}

func TestSetBucketKeepsTheExampleWhenTheNewCallBringsNone(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "keep", "Old title", "new", 0, false, "prog", "L", "R", "v1.0.0")
	SetBucket(cross(cur), "keep", "New title", "known", 5, false, "", "", "", "")
	b := catalogue.Get("keep").(*BucketInfo)
	uassert.Equal(t, "New title", b.Title)
	uassert.Equal(t, "known", b.Verdict)
	uassert.Equal(t, "prog", b.Program)
	uassert.Equal(t, "L", b.Left)
	uassert.Equal(t, "R", b.Right)
	uassert.Equal(t, "v1.0.0", b.Ref)
	SetBucket(cross(cur), "keep", "New title", "known", 5, false, "p2", "L2", "R2", "v1.1.0")
	b = catalogue.Get("keep").(*BucketInfo)
	uassert.Equal(t, "p2", b.Program)
	uassert.Equal(t, "v1.1.0", b.Ref)
}

func TestOverviewLinkIsAbsentWhenTheNewestRefHasNoRuns(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "persist", "v1.8.1", commit, "", 1, 10, "p:1")
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 10, "")
	page := Render("overview/persist")
	uassert.False(t, strings.Contains(page, " on master]"), page)
}

func TestEqualSidesAreNotReportedAsDifferingAtLineOne(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "eq", "Same", "new", 0, false, "p", "x\ny", "x\ny", "v1")
	page := Render("bucket/eq/example")
	uassert.False(t, strings.Contains(page, "first differ"), page)
	uassert.True(t, strings.Contains(page, "left and right are the same."), page)
}

func TestEntryWithoutAnExampleHasNoExampleOrProgramTab(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "listed", "Listed", "intended", 0, false, "", "", "", "")
	page := Render("bucket/listed")
	uassert.False(t, strings.Contains(page, "Example"), page)
	uassert.False(t, strings.Contains(page, "Program"), page)
	uassert.True(t, strings.Contains(Render("bucket/listed/example"), "Not found"), Render("bucket/listed/example"))
	uassert.True(t, strings.Contains(Render("bucket/listed/program"), "Not found"), Render("bucket/listed/program"))
}

func TestExampleSaysWhenItsReleaseNoLongerShowsTheBucket(cur realm, t *testing.T) {
	reset()
	deployer = carol
	official = alice
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "gone", "Gone", "new", 0, false, "p", "a", "b", "master")
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.9.0", commit, "go1", 1, 100, "gone:5")
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 100, "")
	uassert.True(t, strings.Contains(Render("bucket/gone/example"), "**Example** from [master]("+baseURL+":release/master) (the latest run there no longer shows it): Go and Gno"))
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "gone", "Gone", "new", 0, false, "p", "a", "b", "v1.9.0")
	uassert.False(t, strings.Contains(Render("bucket/gone/example"), "no longer"))
}

func TestBucketReleasesSaysAbsentOrNotRunForEveryRelease(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "persist", "v1.1.0", commit, "", 1, 50, "")
	Submit(cross(cur), "lang", "v1.2.0", commit, "go1", 1, 200, "x:31")
	Submit(cross(cur), "lang", "v1.3.0", commit, "go1", 1, 1000, "")
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 200, "x:31")
	page := Render("bucket/x/releases")
	hasLine(t, page, "- [v1.1.0]("+baseURL+":release/v1.1.0): not run")
	hasLine(t, page, "- [v1.2.0]("+baseURL+":release/v1.2.0): 31 of 200 cases")
	hasLine(t, page, "- [v1.3.0]("+baseURL+":release/v1.3.0): absent")
	svg := decodeChart(t, Render("bucket/x/chart"))
	uassert.Equal(t, 3, strings.Count(svg, "<circle"), "a release where the check did not run is not plotted")
}

func TestOverviewBoldsWhereARowChanges(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.1.0", commit, "go1", 1, 10, "x:1")
	Submit(cross(cur), "lang", "v1.2.0", commit, "go1", 1, 10, "x:1")
	Submit(cross(cur), "lang", "v1.3.0", commit, "go1", 1, 10, "")
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 10, "x:1")
	hasLine(t, Render("overview/lang"), "| [x]("+baseURL+":bucket/x) | yes | yes | **no** | **yes** |")
}

func TestReleasePageTitlesMasterWithoutCallingItARelease(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 10, "x:1")
	hasLine(t, Render("release/master"), "## Gno master")
	uassert.False(t, strings.Contains(Render("release/master"), "- lang: run"), "run details are not list items")
}

func TestExamplePagesFitWhenTheLatestRunNoLongerShowsTheBucket(cur realm, t *testing.T) {
	seedCataloguedFrom(cur, 12, "v1.13.0", "v1.12.0")
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.13.0", commit, "go1.27.4", 200, 1000, "bucket-01:1")
	Submit(cross(cur), "persist", "v1.12.0", commit2, "", 201, 500, "other-diff:1")
	for _, id := range []string{"bucket-00", "map-order"} {
		uassert.True(t, strings.Contains(Render("bucket/"+id+"/example"), "(the latest run there no longer shows it)"), id)
		uassert.True(t, assertEveryPageFits(t, "bucket/"+id+"/example") >= 3, id)
	}
}

func TestABucketBothChecksReportKeepsItsCasesReleasesAndSides(cur realm, t *testing.T) {
	reset()
	deployer = carol
	official = alice
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "timeout", "The case did not finish in time", "new", 0, false, "prog", "a", "b", "v1.9.0")
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 1, 200, "timeout:2")
	Submit(cross(cur), "persist", "v1.9.0", commit, "", 2, 100, "timeout:3")
	Submit(cross(cur), "lang", "master", commit, "go1.27.4", 3, 200, "")
	Submit(cross(cur), "persist", "master", commit, "", 4, 100, "timeout:4")
	page := Render("bucket/timeout/releases")
	hasLine(t, page, "- [master]("+baseURL+":release/master): 4 of 300 cases")
	hasLine(t, page, "- [v1.9.0]("+baseURL+":release/v1.9.0): 3 of 100 cases")
	hasLine(t, page, "- [v1.8.1]("+baseURL+":release/v1.8.1): 2 of 200 cases")
	uassert.Equal(t, 3, strings.Count(decodeChart(t, Render("bucket/timeout/chart")), "<circle"))
	example := Render("bucket/timeout/example")
	uassert.True(t, strings.Contains(example, "one tx "), example)
	uassert.False(t, strings.Contains(example, "Gno "), example)
}

func TestABucketNeitherCheckShowsOnTheExampleReleaseKeepsItsNoteAndSides(cur realm, t *testing.T) {
	reset()
	deployer = carol
	official = alice
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "timeout", "The case did not finish in time", "new", 0, false, "prog", "a", "b", "master")
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 1, 200, "timeout:2")
	Submit(cross(cur), "persist", "v1.8.1", commit, "", 2, 100, "timeout:3")
	Submit(cross(cur), "lang", "master", commit, "go1.27.4", 3, 200, "")
	Submit(cross(cur), "persist", "master", commit, "", 4, 100, "")
	example := Render("bucket/timeout/example")
	uassert.True(t, strings.Contains(example, "(the latest run there no longer shows it)"), example)
	uassert.True(t, strings.Contains(example, "Go and Gno"), example)
	uassert.False(t, strings.Contains(example, "left"), example)
}

func TestOfficialRunnerPageFitsWithFourDigitRunIDsAndManyDifferences(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(bob))
	for i := 0; i < 1000; i++ {
		Submit(cross(cur), "lang", "v1.1.0", commit, "go1.27.4", int64(i), 10, "")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	ids := ""
	for i := 10; i < 22; i++ {
		ids += "diff-" + strconv.Itoa(i) + ":1;"
	}
	ids = strings.TrimSuffix(ids, ";")
	for _, ref := range []string{"v1.10.0", "v1.11.0", "v1.12.0", "v1.13.0"} {
		Submit(cross(cur), "lang", ref, commit, "go1.27.4", 1, 1000, ids)
		Submit(cross(cur), "persist", ref, commit2, "", 1, 1000, ids)
	}
	for _, line := range strings.Split(Render("runner/"+alice.String()), "\n") {
		if strings.HasPrefix(line, "- Run 10") {
			uassert.True(t, len(visible(line)) <= rowChars, "one row: "+visible(line))
		}
	}
	uassert.True(t, assertEveryPageFits(t, "runner/"+alice.String()) >= 2)
}

func TestOverviewGridShowsAFortyCharacterTitleWholeAndFitsOneScreen(cur realm, t *testing.T) {
	seed(cur)
	whole := "Shadowing a predeclared name is rejected"
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "fresh-bug", whole, "new", 0, false, "", "", "", "")
	testing.SetRealm(testing.NewUserRealm(alice))
	page := Render("overview/lang")
	hasLine(t, page, "| ["+whole+"]("+baseURL+":bucket/fresh-bug) | no | **yes** |")
	assertFits(t, "overview/lang", page)
}

func TestListTitleKeepsATitleOfFortyCharactersWhole(cur realm, t *testing.T) {
	info := &BucketInfo{Title: "Shadowing a predeclared name is rejected"}
	uassert.Equal(t, info.Title, listTitle("shadowed", info, listTitleMax))
}

// seedReal is the shape of the live board: five refs with long names, ten lang and two persist differences with real titles.
func seedReal(cur realm) {
	reset()
	deployer = carol
	official = alice
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "append-capacity-growth", "append grows to cap==len, quadratic gas", "known", 6613, true, "", "", "", "")
	SetBucket(cross(cur), "builtin-min-max", "min and max (Go 1.21) are rejected", "intended", 0, false, "", "", "", "")
	SetBucket(cross(cur), "interface-method-expression", "Interface method expressions rejected", "known", 5787, false, "", "", "", "")
	SetBucket(cross(cur), "math-pow", "math pow", "new", 0, false, "", "", "", "")
	SetBucket(cross(cur), "nil-dereference", "Unnamed struct nil deref not recoverable", "known", 6612, true, "", "", "", "")
	SetBucket(cross(cur), "out-of-order-array-literal", "Unsized array keys out of order: refused", "known", 6614, true, "", "", "", "")
	SetBucket(cross(cur), "panic-message-text", "Panic message text differs from Go", "known", 6538, false, "", "", "", "")
	SetBucket(cross(cur), "panic-nil-recover", "panic(nil) recovers as nil (Go 1.17)", "intended", 0, false, "", "", "", "")
	SetBucket(cross(cur), "shadowed-builtin-name", "Shadowing a predeclared name is rejected", "intended", 0, false, "", "", "", "")
	SetBucket(cross(cur), "slice-to-array-pointer", "Slice to array pointer rejected", "known", 4337, false, "", "", "", "")
	SetBucket(cross(cur), "foreign-object-direct-write", "Another realm's object: no direct writes", "intended", 0, false, "", "", "", "")
	SetBucket(cross(cur), "unreal-object-single-op", "Fresh aliased arg gives unreal object", "known", 5694, false, "", "", "", "")
	testing.SetRealm(testing.NewUserRealm(alice))
	lang := "append-capacity-growth:37;builtin-min-max:1;interface-method-expression:1;math-pow:1;nil-dereference:16;out-of-order-array-literal:1;panic-message-text:110;panic-nil-recover:17;shadowed-builtin-name:1;slice-to-array-pointer:1"
	persist := "foreign-object-direct-write:6;unreal-object-single-op:6"
	for i, ref := range []string{"v1.7.0", "v1.7.1", "v1.8.0", "v1.8.1", "master"} {
		Submit(cross(cur), "lang", ref, commit, "go1.27.4", int64(i+1), 200, lang)
		Submit(cross(cur), "persist", ref, commit2, "", int64(i+1), 100, persist)
	}
}

func TestEveryViewOfTheLiveBoardFitsOneScreen(cur realm, t *testing.T) {
	seedReal(cur)
	for _, p := range []string{"", "overview/lang", "overview/persist", "about", "releases", "differences", "differences/2", "differences/3", "release/master", "release/v1.8.1", "bucket/append-capacity-growth", "bucket/nil-dereference"} {
		assertFits(t, p, Render(p))
	}
	uassert.Equal(t, 3, assertEveryPageFits(t, "differences"))
	for _, p := range []string{"", "overview/lang", "overview/persist"} {
		uassert.True(t, len(visible(strings.Split(Render(p), "\n")[2])) <= rowChars, p+": the headline takes one row")
	}
}

func TestHeadlineTakesOneRowWithTheLongestRealRefNames(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.10.0", commit, "go1", 1, 1000, "x:1;y:1")
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 1000, "x:1;y:1")
	for _, answer := range []string{"Yes: 2 on both.", "No: 12 vs 10, 10 shared."} {
		if strings.HasPrefix(answer, "No") {
			Submit(cross(cur), "lang", "master", commit, "go1", 2, 1000, "a:1;b:1;c:1;d:1;e:1;f:1;g:1;h:1;i:1;j:1;k:1;l:1")
			Submit(cross(cur), "lang", "v1.10.0", commit, "go1", 2, 1000, "a:1;b:1;c:1;d:1;e:1;f:1;g:1;h:1;i:1;j:1")
		}
		line := strings.Split(Render("overview/lang"), "\n")[2]
		uassert.True(t, strings.Contains(line, answer), line)
		uassert.True(t, len(visible(line)) <= rowChars, line)
	}
}
