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
	hasLine(t, page, "- [v1.8.1]("+baseURL+":release/v1.8.1): lang 5 differences (3 new since v1.7.1), persist 0 differences (first release checked)")
	hasLine(t, page, "- [v1.7.1]("+baseURL+":release/v1.7.1): lang 2 differences (first release checked)")
	uassert.True(t, strings.Index(page, "[v1.8.1]") < strings.Index(page, "[v1.7.1]"), "newest first")
	uassert.False(t, strings.Contains(page, "+0"))
	uassert.True(t, strings.Contains(page, "New means the difference appeared there. Gone means it is no longer shown."))
	uassert.False(t, strings.Contains(page, "bucket"))
	uassert.False(t, strings.Contains(page, "v1.9.0"), "a release with only other runners must not appear")
}

func TestReleasesSayInWordsWhatChangedSincethePreviousRun(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.1.0", commit, "go1", 1, 10, "a:1;b:1")
	Submit(cross(cur), "lang", "v1.2.0", commit, "go1", 1, 10, "a:1;b:1")
	Submit(cross(cur), "lang", "v1.3.0", commit, "go1", 1, 10, "a:1;c:1;d:1")
	page := Render("releases")
	hasLine(t, page, "- [v1.3.0]("+baseURL+":release/v1.3.0): lang 3 differences (2 new, 1 gone since v1.2.0)")
	hasLine(t, page, "- [v1.2.0]("+baseURL+":release/v1.2.0): lang 2 differences (no change since v1.1.0)")
	hasLine(t, page, "- [v1.1.0]("+baseURL+":release/v1.1.0): lang 2 differences (first release checked)")
	uassert.False(t, strings.Contains(page, "(+"))
}

func TestHomeOpensOnTheLangCheck(cur realm, t *testing.T) {
	seed(cur)
	uassert.Equal(t, Render("overview/lang"), Render(""))
	uassert.True(t, strings.Contains(Render(""), "**lang** | [persist]("+baseURL+":overview/persist)"))
	uassert.True(t, strings.Contains(Render("overview/persist"), "[lang]("+baseURL+":overview/lang) | **persist**"))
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

func TestOverviewHeadlineWithoutATaggedReleaseOrARun(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 10, "x:1")
	uassert.True(t, strings.Contains(Render("overview/lang"), "Go code shows 1 difference on master."))
	uassert.True(t, strings.Contains(Render("overview/persist"), "No official persist run on master yet."))
	uassert.True(t, strings.Contains(Render("overview/x"), "# Not found"))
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

func TestOnlyAKnownIssueCanBeFound(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "known", func() { SetBucket(cross(cur), "a", "T", "new", 0, true, "", "", "", "") })
	uassert.AbortsContains(t, cur, "known", func() { SetBucket(cross(cur), "a", "T", "intended", 0, true, "", "", "", "") })
	SetBucket(cross(cur), "a", "T", "known", 5, true, "", "", "", "")
	uassert.True(t, catalogueEntry("a").Found)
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

func TestHomeWithoutOfficialRunner(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No official runner is set yet."))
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
	uassert.True(t, strings.Contains(first, "- [r0000000001]"), "a list shows every release")
	uassert.Equal(t, 13, strings.Count(first, "\n- [r00"))
	uassert.True(t, strings.Contains(Render("bucket/x/releases/2"), "# Not found"))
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
	uassert.True(t, strings.Contains(Render("bucket/gone/example"), "**Example** from [master]("+baseURL+":release/master) (the latest run there no longer shows it): the two sides first differ at line 1."))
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

func TestListTitleKeepsATitleOfFortyCharactersWhole(cur realm, t *testing.T) {
	info := &BucketInfo{Title: "Shadowing a predeclared name is rejected"}
	uassert.Equal(t, info.Title, listTitle("shadowed", info, listTitleMax))
}

func TestDifferencesPagerDoesNotClaimAnAge(cur realm, t *testing.T) {
	seedMany(cur, 60)
	page := Render("differences/2")
	uassert.False(t, strings.Contains(page, "Newer"))
	uassert.False(t, strings.Contains(page, "Older"))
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

func TestEqualSidesAreNotReportedAsDifferingAtLineOne(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "eq", "Same", "new", 0, false, "p", "x\ny", "x\ny", "v1")
	page := Render("bucket/eq/example")
	uassert.False(t, strings.Contains(page, "first differ"), page)
	uassert.True(t, strings.Contains(page, "the two sides are the same."), page)
}

// navLinks spells the expected navigation out, so the test does not reuse nav.
func navLinks(current string) string {
	names := []string{"Overview", "Forecast", "Releases", "Differences", "About"}
	paths := []string{"", "forecast", "releases", "differences", "about"}
	parts := []string{}
	for i, n := range names {
		url := baseURL
		if paths[i] != "" {
			url += ":" + paths[i]
		}
		if paths[i] == current {
			parts = append(parts, "**"+n+"**")
		} else {
			parts = append(parts, "["+n+"]("+url+")")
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
	for _, p := range []string{"", "forecast", "releases", "differences", "about"} {
		first := strings.Split(Render(p), "\n")[0]
		uassert.Equal(t, navLinks(p), first, p)
	}
	uassert.Equal(t, navLinks(""), strings.Split(Render("overview/lang"), "\n")[0])
	for _, p := range []string{"release/v1.8.1", "bucket/slice-cap", "bucket/slice-cap/example", "bucket/slice-cap/program", "bucket/slice-cap/chart", "bucket/slice-cap/releases", "runner/" + alice.String()} {
		uassert.Equal(t, navLinks("-"), strings.Split(Render(p), "\n")[0], p)
	}
}

func TestEveryPageOpensWithAHeading(cur realm, t *testing.T) {
	seed(cur)
	for _, p := range []string{"", "overview/persist", "forecast", "releases", "differences", "about", "release/v1.8.1", "bucket/slice-cap", "bucket/slice-cap/example", "runner/" + alice.String()} {
		uassert.True(t, strings.HasPrefix(strings.SplitN(Render(p), "\n\n", 2)[1], "# "), p)
	}
}

func TestHomeIsALandingPage(cur realm, t *testing.T) {
	seed(cur)
	for _, p := range []string{"", "overview/lang", "overview/persist"} {
		page := Render(p)
		for _, want := range []string{
			"\n\n# Doppelgopher\n\n",
			"deploys your realm on the Gno releases you pick, runs its tests there, and names the first release that breaks it.",
			"It also diffs the GnoVM against Go",
			"<gno-columns>", "<gno-columns-sep />", "</gno-columns>",
			"**3 Gno bugs filed**",
			"[#5694](https://github.com/gnolang/gno/issues/5694#issuecomment-7636894117)",
			"Clone [the repo](https://github.com/Aureliolo/doppelgopher), build it with `go build -o doppelgopher ./cmd/doppelgopher` and run `./doppelgopher releases -pkg ../myrealm`.",
			"- [Forecast](" + baseURL + ":forecast)", "- [Releases](" + baseURL + ":releases)", "- [Differences](" + baseURL + ":differences)", "- [About](" + baseURL + ":about)",
		} {
			uassert.True(t, strings.Contains(page, want), p+" lacks: "+want)
		}
		for _, n := range []string{"6612", "6613", "6614"} {
			uassert.True(t, strings.Contains(page, "[#"+n+"](https://github.com/gnolang/gno/issues/"+n+")"), p+n)
		}
		if at := strings.Index(page, "\n| Difference"); at >= 0 {
			uassert.True(t, strings.Index(page, "# Doppelgopher") < at, p+": the pitch sits above the table")
		}
	}
	uassert.True(t, strings.Contains(Render(""), "\n\n# Doppelgopher\n\n![Doppelgopher logo, a gopher in a gnome hat]("+logoURL+")\n\n"))
	uassert.True(t, strings.Contains(Render("about"), logoCredit))
	uassert.True(t, strings.Contains(Render(""), "**5 differences**\n\nbetween Go and Gno on v1.8.1."))
}

func TestHomeCountsOnlyGoAgainstGnoDifferencesAsSuch(cur realm, t *testing.T) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "persist", "v1.8.1", commit, "", 1, 10, "pp:1;qq:1")
	page := Render("")
	uassert.True(t, strings.Contains(page, "**5 differences**\n\nbetween Go and Gno on v1.8.1."), page)
	uassert.True(t, strings.Contains(page, "2 persist differences"), page)
	uassert.False(t, strings.Contains(page, "## Go against Gno"), "the table also holds the persist tab")
}

func TestHomeRunLineWorksOnAFreshClone(cur realm, t *testing.T) {
	seed(cur)
	page := Render("")
	uassert.True(t, strings.Contains(page, "go build -o doppelgopher ./cmd/doppelgopher"), page)
	uassert.True(t, strings.Index(page, "go build -o doppelgopher") < strings.Index(page, "./doppelgopher releases"), "build comes first")
}

func TestHomeLogoIsSmallAndPhoneCodeBoxesFit(cur realm, t *testing.T) {
	uassert.True(t, strings.HasSuffix(logoURL, "/logo-128.png"), logoURL)
	uassert.True(t, exampleWrap <= 30, "a code box on a 390 px phone holds 32 characters")
	uassert.True(t, overviewColumns <= 2, "more columns squeeze the cells")
}

func TestReleasesAndDifferencesHaveHeadingsForTheContentsBox(cur realm, t *testing.T) {
	seed(cur)
	for _, p := range []string{"releases", "differences", "bucket/slice-cap", "bucket/slice-cap/example", "bucket/slice-cap/program", "bucket/slice-cap/chart", "bucket/slice-cap/releases"} {
		uassert.True(t, strings.Count(Render(p), "\n## ") >= 1, p)
	}
	uassert.True(t, strings.Count(Render("releases"), "\n## ") >= 2)
}

func TestHomeLeadsWithTheForecastWhenThereIsOne(cur realm, t *testing.T) {
	seedForecast(cur)
	page := Render("")
	uassert.True(t, strings.Contains(page, "> [!WARNING] v1.9.0 breaks 3 of 309 mainnet realms: 1 refuses to deploy, 2 fail a test\n"), page)
	uassert.True(t, strings.Contains(page, "**3 of 309**\n\nmainnet realms break on v1.9.0."))
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1", 1, 10, "x:1")
	uassert.True(t, strings.Contains(Render(""), "**No forecast yet**"))
	uassert.False(t, strings.Contains(Render(""), "[!WARNING]"))
}

func TestOverviewTableShowsWhereEachDifferenceAppears(cur realm, t *testing.T) {
	seed(cur)
	page := Render("overview/lang")
	hasLine(t, page, "- [Fresh bug]("+baseURL+":bucket/fresh-bug): v1.7.1 no, v1.8.1 **yes**")
	uassert.Equal(t, 5, strings.Count(page, "): v1.7.1 "), "every row is shown")
	uassert.False(t, strings.Contains(page, "| ---"), "a list fits a phone, a table does not")
	uassert.True(t, strings.Contains(page, "**lang** | [persist]("+baseURL+":overview/persist)"))
	persist := Render("overview/persist")
	uassert.True(t, strings.Contains(persist, "[lang]("+baseURL+":overview/lang) | **persist**"))
	uassert.True(t, strings.Contains(persist, "No differences found."))
	uassert.False(t, strings.Contains(persist, "- [y]"))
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
	hasLine(t, lang, "- [x]("+baseURL+":bucket/x): v1.2.0 yes, v1.3.0 yes")
	hasLine(t, Render("overview/persist"), "- [y]("+baseURL+":bucket/y): v1.2.0 yes, v1.3.0 yes")
	Submit(cross(cur), "lang", "v9.0.0", commit, "go1", 1, 10, "")
	hasLine(t, Render("overview/persist"), "- [y]("+baseURL+":bucket/y): v1.3.0 yes, v9.0.0 -")
}

func TestOverviewPutsChangesBeforeWhatIsSteady(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.9.0", commit, "go1", 1, 10, "a-steady:1;b-steady:1;only-release:1")
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 10, "a-steady:1;b-steady:1")
	page := Render("overview/lang")
	hasLine(t, page, "- [only-release]("+baseURL+":bucket/only-release): v1.9.0 yes, master **no**")
	uassert.True(t, strings.Index(page, "only-release") < strings.Index(page, "a-steady"), "changes first")
	uassert.Equal(t, 3, strings.Count(page, "): v1.9.0 "))
}

func TestOverviewTableShowsOnePageOfRowsAndLinksTheRest(cur realm, t *testing.T) {
	seedMany(cur, 40)
	page := Render("overview/lang")
	uassert.Equal(t, listPerPage, strings.Count(page, "\n- [bucket-"))
	uassert.True(t, strings.Contains(page, "Showing 25 of 40, changes first. [All differences]("+baseURL+":differences)"))
}

func TestOverviewAsksItsQuestionAndExplainsTheTwoChecks(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1", 1, 10, "x:1")
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 10, "x:1;y:1")
	lang := Render("overview/lang")
	uassert.True(t, strings.Contains(lang, "Do master and v1.8.1 show the same differences? No: 2 vs 1, 1 shared."), lang)
	uassert.True(t, strings.Contains(lang, "lang: the same code in Go and in Gno. persist: one transaction against many."))
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "persist", "v1.8.1", commit, "", 1, 10, "x:1")
	Submit(cross(cur), "persist", "master", commit, "", 1, 10, "x:1")
	uassert.True(t, strings.Contains(Render("overview/persist"), "show the same differences? Yes: 1 on both."))
}

func TestOverviewBoldsWhereARowChanges(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.1.0", commit, "go1", 1, 10, "x:1")
	Submit(cross(cur), "lang", "v1.2.0", commit, "go1", 1, 10, "x:1")
	Submit(cross(cur), "lang", "v1.3.0", commit, "go1", 1, 10, "")
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 10, "x:1")
	hasLine(t, Render("overview/lang"), "- [x]("+baseURL+":bucket/x): v1.3.0 no, master **yes**")
}

func TestOverviewGridShowsAFortyCharacterTitleWhole(cur realm, t *testing.T) {
	seed(cur)
	whole := "Shadowing a predeclared name is rejected"
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "fresh-bug", whole, "new", 0, false, "", "", "", "")
	testing.SetRealm(testing.NewUserRealm(alice))
	hasLine(t, Render("overview/lang"), "- ["+whole+"]("+baseURL+":bucket/fresh-bug): v1.7.1 no, v1.8.1 **yes**")
}

func TestNoTableHasMoreThanFourColumns(cur realm, t *testing.T) {
	seedReal(cur)
	for _, p := range []string{"", "overview/lang", "overview/persist", "forecast", "releases", "differences", "about", "release/master", "bucket/nil-dereference", "bucket/nil-dereference/releases", "runner/" + alice.String()} {
		page := Render(p)
		uassert.False(t, strings.Contains(page, "# Not found"), p)
		for _, line := range strings.Split(page, "\n") {
			if strings.HasPrefix(line, "|") {
				uassert.True(t, strings.Count(line, "|") <= 5, p+": "+line)
			}
		}
	}
}

func TestAboutExplainsTheBoardWithoutClaimingANightlyRun(cur realm, t *testing.T) {
	seed(cur)
	page := Render("about")
	for _, want := range []string{
		"\n\n# About\n\n",
		"[github.com/Aureliolo/doppelgopher](https://github.com/Aureliolo/doppelgopher)",
		"- **forecast** deploys every realm it is given on a Gno release",
		"- **lang** runs random programs",
		"- **persist** runs random realms three ways: as one transaction, as one transaction per operation, and as one crossing call, which is one call into another realm.",
		"\n## Verdicts\n", "A list shows this word only while such a difference exists.",
		"A **difference** (the tool calls it a bucket) groups differing cases by one cause.",
		"- **unreported**: on no list", "- **found**: ", "- **known**: ", "- **intended**: ", "- **uncatalogued**: ",
		"The official runner is this address:\n\n[`" + alice.String() + "`](" + baseURL + ":runner/" + alice.String() + ")\n\n",
		"Its latest run on this board is from " + stamp() + ".",
		"Releases checked with different Go versions are not strictly comparable.",
	} {
		uassert.True(t, strings.Contains(page, want), "about lacks: "+want)
	}
	uassert.False(t, strings.Contains(page, "night"), "the board must not claim a schedule it cannot show")
}

func TestDifferencesListsTheNewestRelease(cur realm, t *testing.T) {
	seed(cur)
	page := Render("differences")
	hasLine(t, page, "# Differences on v1.8.1")
	hasLine(t, page, "- [Found by the tool]("+baseURL+":bucket/own-find) (lang): 4 of 100 cases, found, [#77](https://github.com/gnolang/gno/issues/77).")
	hasLine(t, page, "- [Append growth differs]("+baseURL+":bucket/slice-cap) (lang): 3 of 100 cases, known, [#4242](https://github.com/gnolang/gno/issues/4242).")
	hasLine(t, page, "- [Fresh bug]("+baseURL+":bucket/fresh-bug) (lang): 2 of 100 cases, unreported.")
	hasLine(t, page, "- [zero-day]("+baseURL+":bucket/zero-day) (lang): 1 of 100 cases, uncatalogued.")
	hasLine(t, page, "Verdicts: [what the words mean]("+baseURL+":about#verdicts).")
	uassert.False(t, strings.Contains(page, "## Verdicts"), "a heading holding only a link is dropped")
	uassert.False(t, strings.Contains(page, "Page "), "five rows need one page")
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
	uassert.False(t, strings.Contains(listTitle("x", catalogueEntry("long-title"), listTitleMax), "|"))
}

func TestVerdictNewReadsAsUnreported(cur realm, t *testing.T) {
	seed(cur)
	uassert.True(t, strings.Contains(Render("bucket/fresh-bug"), "**Verdict:** unreported. "))
	uassert.False(t, strings.Contains(Render("differences"), ", new."))
	uassert.True(t, strings.Contains(Render("about"), "**unreported**: on no list"))
}

func TestOwnFindsAreSeparateFromKnownIssues(cur realm, t *testing.T) {
	seed(cur)
	page := Render("release/v1.8.1")
	hasLine(t, page, "- [Found by the tool]("+baseURL+":bucket/own-find) (lang): 4 of 100 cases, found, [#77](https://github.com/gnolang/gno/issues/77).")
	hasLine(t, page, "- [Append growth differs]("+baseURL+":bucket/slice-cap) (lang): 3 of 100 cases, known, [#4242](https://github.com/gnolang/gno/issues/4242).")
	uassert.True(t, strings.Contains(Render("bucket/own-find"), "**Verdict:** found by Doppelgopher, [#77](https://github.com/gnolang/gno/issues/77). "))
	uassert.True(t, strings.Contains(Render("bucket/slice-cap"), "**Verdict:** known, [#4242](https://github.com/gnolang/gno/issues/4242). "))
}

func TestReleasePageListsEveryDifferenceWithVerdictAndIssue(cur realm, t *testing.T) {
	seed(cur)
	page := Render("release/v1.8.1")
	hasLine(t, page, "# Gno release v1.8.1")
	hasLine(t, page, "- lang: commit [22222222]("+commitURLOf(commit2)+"), 100 cases, go1.27.4")
	hasLine(t, page, "- persist: commit [22222222]("+commitURLOf(commit2)+"), 50 cases")
	uassert.False(t, strings.Contains(page, "seed"))
	hasLine(t, page, "- [Fresh bug]("+baseURL+":bucket/fresh-bug) (lang): 2 of 100 cases, unreported.")
	hasLine(t, page, "- [Map iteration order differs]("+baseURL+":bucket/map-order) (lang): 5 of 100 cases, intended.")
	hasLine(t, page, "- [zero-day]("+baseURL+":bucket/zero-day) (lang): 1 of 100 cases, uncatalogued.")
	uassert.False(t, strings.Contains(page, "Page "), "five rows need one page")
	uassert.False(t, strings.Contains(page, "99"), "other runners must not appear")
	uassert.True(t, strings.Contains(Render("release/v1.8.1/2"), "# Not found"))
	missing := Render("release/v1.9.0")
	uassert.True(t, strings.Contains(missing, "# Not found") && strings.Contains(missing, "No official run exists for that release."), missing)
	uassert.False(t, strings.Contains(missing, "v1.9.0"))
}

func TestReleasePageWarnsWhenTheGoVersionDiffers(cur realm, t *testing.T) {
	seed(cur)
	uassert.True(t, strings.Contains(Render("release/v1.7.1"), "This lang run used go1.26.0, the newest used go1.27.4."))
	uassert.False(t, strings.Contains(Render("release/v1.8.1"), "the newest used"))
}

func TestReleasePageOmitsGoVersionForPersist(cur realm, t *testing.T) {
	seed(cur)
	uassert.True(t, strings.Contains(Render("release/v1.8.1"), "- persist: commit [22222222]("+commitURLOf(commit2)+"), 50 cases\n"))
}

func TestReleasePageTitlesMasterWithoutCallingItARelease(cur realm, t *testing.T) {
	reset()
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "master", commit, "go1", 1, 10, "x:1")
	hasLine(t, Render("release/master"), "# Gno master")
}

func TestBucketSummaryHasTitleVerdictFactsAndTabs(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/slice-cap")
	uassert.Equal(t, navLinks("-"), strings.Split(page, "\n")[0])
	hasLine(t, page, "# Append growth differs")
	hasLine(t, page, bucketTabLinks("slice-cap", "Summary"))
	uassert.True(t, strings.Contains(page, "**Verdict:** known, [#4242](https://github.com/gnolang/gno/issues/4242). Someone else filed the issue."))
	hasLine(t, page, "- Seen on 2 of 2 releases, first on [v1.7.1]("+baseURL+":release/v1.7.1).")
	hasLine(t, page, "- Newest sighting: [v1.8.1]("+baseURL+":release/v1.8.1), 3 of 100 cases.")
	uassert.True(t, strings.Contains(page, "- Check: lang. Go is what Go printed. Gno is what Gno printed.\n"))
	uassert.True(t, strings.Contains(Render("bucket/slice-cap"), "\n## Summary\n"))
	hasLine(t, page, "- Id: `slice-cap`")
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

func TestProgramPageSaysWhatIsLeftOutInASentenceAboveTheCode(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	SetBucket(cross(cur), "p", "P", "new", 0, false, "// Imports and the helpers that print each result (pI, try, ...) are left out.\n\nfunc main() {}", "@p:\n1", "@p:\n2", "")
	official = alice
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1", commit, "go1", 1, 10, "p:1")
	page := Render("bucket/p/program")
	uassert.True(t, strings.Contains(page, "## Program\n\nImports and the helpers that print each result \\(pI, try, ...\\) are left out.\n\n```\n 1 | func main() {}\n```\n"), page)
	uassert.False(t, strings.Contains(page, "//"))
	ex := Render("bucket/p/example")
	uassert.True(t, strings.Contains(ex, "A line such as `@name:` marks one check in the program and names it."), ex)
	uassert.False(t, strings.Contains(Render("bucket/slice-cap/example"), "@name"))
}

func TestBucketPageOmitsIssueLineWithoutIssue(cur realm, t *testing.T) {
	seed(cur)
	uassert.True(t, strings.Contains(Render("bucket/fresh-bug"), "**Verdict:** unreported. "))
	uassert.False(t, strings.Contains(Render("bucket/fresh-bug"), "issues/0"))
}

func TestChartTabExplainsItsDots(cur realm, t *testing.T) {
	seed(cur)
	uassert.True(t, strings.Contains(Render("bucket/slice-cap/chart"), "A filled dot means the difference is present on that release, a ring means it is absent."))
}

func TestUncataloguedBucketHasChartAndReleasesButNoExample(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/zero-day")
	hasLine(t, page, "**zero-day** has no catalogue entry yet.")
	uassert.False(t, strings.Contains(page, "Example"), "no Example tab without an example")
	uassert.True(t, strings.Contains(Render("bucket/zero-day/example"), "# Not found"))
	uassert.True(t, strings.Contains(decodeChart(t, Render("bucket/zero-day/chart")), "<circle"))
	hasLine(t, Render("bucket/zero-day/releases"), "- [v1.7.1]("+baseURL+":release/v1.7.1): absent")
	hasLine(t, Render("bucket/zero-day/releases"), "- [v1.8.1]("+baseURL+":release/v1.8.1): 1 of 100 cases")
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
	hasLine(t, Render("bucket/old-bug"), "**old-bug** has no catalogue entry yet.")
	hasLine(t, Render("bucket/old-bug/releases"), "- [r0000000012]("+baseURL+":release/r0000000012): absent")
	uassert.Equal(t, 12, strings.Count(decodeChart(t, Render("bucket/old-bug/chart")), "<circle"))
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
	uassert.True(t, strings.Contains(persist, "Left is the whole list as one transaction or one crossing call. Right is one transaction per operation."))
	uassert.True(t, strings.Contains(persist, "Left says it was not run and Right holds the error."))
	uassert.False(t, strings.Contains(persist, "what Go printed"))
}

func TestExampleShowsBothSidesInColumnsAndSaysWhereTheyDiffer(cur realm, t *testing.T) {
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
	hasLine(t, page, "**Example** from [v1.8.1]("+baseURL+":release/v1.8.1): the two sides first differ at line 3.")
	want := "<gno-columns>\n**Left**\n\n```\n 1 | line1\n 2 | line2\n 3 | state=old\n 4 | line4\n```\n<gno-columns-sep />\n**Right**\n\n```\n 1 | line1\n 2 | line2\n 3 | state=new\n 4 | line4\n```\n</gno-columns>\n"
	uassert.True(t, strings.Contains(page, want), page)
	uassert.False(t, strings.Contains(page, "Page "), "an example is shown whole")
}

func TestExampleWithoutAReleaseStillShowsBothSides(cur realm, t *testing.T) {
	seed(cur)
	page := Render("bucket/slice-cap/example")
	hasLine(t, page, "**Example**: the two sides first differ at line 1.")
	uassert.True(t, strings.Contains(page, "**Go**\n\n```\n 1 | cap=4\n```\n"), page)
	uassert.True(t, strings.Contains(page, "**Gno**\n\n```\n 1 | cap=8\n```\n"), page)
}

func TestLongLinesWrapAndShowWhereTheyContinue(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	long := "Op0: unexpected unreal object: " + strings.Repeat("type=*gnolang.HeapItemValue oid=abc ", 6)
	SetBucket(cross(cur), "wide", "W", "new", 0, false, "p", "l", long, "")
	out := Render("bucket/wide/example")
	continued := 0
	for _, row := range strings.Split(out[strings.Index(out, "**Right**"):], "\n") {
		uassert.True(t, len(row) <= exampleWrap || strings.HasPrefix(row, "**") || strings.HasPrefix(row, "</"), row)
		if strings.HasPrefix(row, ".. | ") {
			continued++
		}
	}
	uassert.True(t, continued >= 2, "a wrapped line shows .. in place of its number")
	uassert.Equal(t, strings.Join(strings.Fields(long), " "), strings.Join(strings.Fields(wrap(long, exampleWrap)), " "))
}

func TestProgramIsShownWholeOnOnePage(cur realm, t *testing.T) {
	reset()
	deployer = carol
	testing.SetRealm(testing.NewUserRealm(carol))
	var prog []string
	for i := 1; i <= 150; i++ {
		prog = append(prog, "x"+strconv.Itoa(i)+" := compute()")
	}
	SetBucket(cross(cur), "long", "L", "new", 0, false, strings.Join(prog, "\n"), "l", "r", "")
	page := Render("bucket/long/program")
	uassert.True(t, strings.Contains(page, bucketTabLinks("long", "Program")))
	uassert.Equal(t, 150, strings.Count(page, "| x"))
	uassert.True(t, strings.Contains(page, "150 | x150 := compute()\n"))
	uassert.False(t, strings.Contains(page, "Page "))
	uassert.True(t, strings.Contains(Render("bucket/long/program/2"), "# Not found"))
	uassert.False(t, strings.Contains(Render("bucket/long/example"), "x1 :="), "the program is not on the example view")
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
	uassert.True(t, strings.Contains(example, "**Left**"), example)
	uassert.False(t, strings.Contains(example, "**Gno**"), example)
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
	uassert.True(t, strings.Contains(example, "**Go**") && strings.Contains(example, "**Gno**"), example)
	uassert.False(t, strings.Contains(example, "**Left**"), example)
}

func TestRunnerPageListsOnlyThatRunnersRunsNewestFirst(cur realm, t *testing.T) {
	seed(cur)
	page := Render("runner/" + bob.String())
	hasLine(t, page, "# Runner")
	hasLine(t, page, "`"+bob.String()+"`")
	hasLine(t, page, "- Run 6, "+stamp()+", lang on v1.9.0 ([01234567]("+commitURLOf(commit)+")), 100 cases, 1 difference")
	hasLine(t, page, "- Run 5, "+stamp()+", lang on v1.8.1 ([01234567]("+commitURLOf(commit)+")), 100 cases, 1 difference")
	uassert.True(t, strings.Index(page, "- Run 6,") < strings.Index(page, "- Run 5,"))
	uassert.False(t, strings.Contains(page, "- Run 3,"), "another runner's run must not appear")
	uassert.False(t, strings.Contains(page, "is the official runner"))
	hasLine(t, Render("runner/"+alice.String()), "`"+alice.String()+"` is the official runner.")
	uassert.True(t, strings.Contains(Render("runner/"+alice.String()), ", lang on [v1.8.1]("+baseURL+":release/v1.8.1) ("), "an official run links its release")
	uassert.False(t, strings.Contains(page, "]("+baseURL+":release/"), "another runner's release page shows official runs, so it is not linked")
	uassert.True(t, strings.Contains(Render("runner/"+carol.String()), "No runs from this address."))
}

func TestRunnerPageListsEveryRunInPagesOfTwentyFive(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(bob))
	for i := 1; i <= 51; i++ {
		Submit(cross(cur), "lang", "v1", commit, "", int64(i), 10, "")
	}
	base := "runner/" + bob.String()
	total := 0
	for page := 1; page <= 3; page++ {
		total += strings.Count(Render(base+"/"+strconv.Itoa(page)), "\n- Run ")
	}
	uassert.Equal(t, 51, total)
	uassert.True(t, strings.Contains(Render(base), "- Run 51, "))
	uassert.True(t, strings.Contains(Render(base+"/3"), "- Run 1, "))
	uassert.True(t, strings.Contains(Render(base+"/4"), "# Not found"))
	uassert.True(t, strings.Contains(Render(base), "[Older]("+baseURL+":"+base+"/2)"))
	uassert.False(t, strings.Contains(Render(base), "[Newer]"))
}

func TestUnknownPagesAreNotFoundAndNeverEchoed(cur realm, t *testing.T) {
	seed(cur)
	for _, p := range []string{"nothing", "release/<script>", "release/v9.9.9", "bucket/Bad_Id", "bucket/never-seen", "runner/nope", "releases/0", "releases/9", "releases/x", "differences/9", "forecast/2", "about/1",
		"bucket/slice-cap/nothing", "bucket/slice-cap/chart/2", "bucket/slice-cap/example/0", "overview/x", "overview/lang/2", "bucket/slice-cap/program/9", "bucket/never-seen/program", "bucket/slice-cap/example/9", "bucket/slice-cap/releases/9", "bucket/slice-cap/releases/2/3",
		"bucket/slice-cap/2", "bucket/never-seen/chart", "forecast/x", "forecast/v1.9.0/x", "forecast/v1.9.0/owner/a%b", "forecast/v1.9.0/owner/", "runner/" + alice.String() + "/9", "runner/" + alice.String() + "/0", "runner/nope/2"} {
		page := Render(p)
		uassert.True(t, strings.Contains(page, "\n\n# Not found\n"), p)
		uassert.Equal(t, navLinks("-"), strings.Split(page, "\n")[0], p)
		uassert.True(t, strings.Contains(page, "]("+baseURL+":differences)"), p+": it names a next step")
		uassert.False(t, strings.Contains(page, "script"), p)
		uassert.False(t, strings.Contains(page, "9.9.9"), p)
	}
	uassert.True(t, strings.Contains(Render("bucket/never-seen"), "No difference has that name."))
}

// The gate runs this package at a second path too, so a link hard-coded to
// one path fails there.
func TestEveryLinkUsesTheDeployedPath(cur realm, t *testing.T) {
	seed(cur)
	uassert.Equal(t, ownBase(cross(cur)), baseURL)
	pages := []string{"", "forecast", "releases", "differences", "about", "release/v1.8.1", "bucket/slice-cap", "bucket/slice-cap/example", "bucket/slice-cap/program", "overview/lang", "bucket/slice-cap/chart", "bucket/slice-cap/releases",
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
			if !strings.HasPrefix(target, "https://github.com/") && target != logoURL && !strings.HasPrefix(target, "data:image/svg+xml;base64,") {
				uassert.True(t, strings.HasPrefix(target, baseURL), p+": "+target)
			}
			links++
		}
	}
	uassert.True(t, links > 20, "too few links checked")
}

func TestLongListsPageAndKeepEveryEntryReachable(cur realm, t *testing.T) {
	seedMany(cur, 60)
	seen := 0
	for page := 1; page <= 3; page++ {
		seen += strings.Count(Render("differences/"+strconv.Itoa(page)), "\n- [bucket-")
	}
	uassert.Equal(t, 60, seen)
	uassert.True(t, strings.Contains(Render("differences/4"), "# Not found"))
	uassert.True(t, strings.Contains(Render("differences"), "[Next]("+baseURL+":differences/2)"))
	uassert.False(t, strings.Contains(Render("differences/3"), "[Next]"))
	uassert.True(t, strings.Contains(Render("differences/3"), "[Previous]("+baseURL+":differences/2)"))
	uassert.Equal(t, 14, strings.Count(Render("releases"), "\n- ["), "fourteen releases fit one page")
	uassert.True(t, strings.Contains(Render("releases"), "- [master]"))
}

func TestViewsWithoutOfficialRunnerStayShort(cur realm, t *testing.T) {
	reset()
	for _, p := range []string{"forecast", "releases", "differences"} {
		page := Render(p)
		uassert.Equal(t, navLinks(p), strings.Split(page, "\n")[0])
		uassert.True(t, strings.Contains(page, "No official runner is set yet."), p)
	}
}

func seedForecast(cur realm) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.9.0", commit2, "go1.27.4", 7, 100, "fresh-bug:1")
	SubmitForecast(cross(cur), "v1.9.0", commit2, 309, 3, "gno.land/r/a/one\tfail\told break\ngno.land/r/b/two\trefused\tnew `tick` break\ngno.land/r/c/three\tfail\tboom")
}

func TestSubmitForecastOnlyFromTheOfficialRunner(cur realm, t *testing.T) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "official", func() { SubmitForecast(cross(cur), "v1.9.0", commit, 10, 0, "") })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, 0, SubmitForecast(cross(cur), "v1.9.0", commit, 10, 0, ""))
}

func TestSubmitForecastRefusesBadInput(cur realm, t *testing.T) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	good := "gno.land/r/a/one\tfail\treason"
	bad := []string{
		good + "\ngno.land/r/a/two\tfail",
		"gno.land/r/a/one\tbroken\treason",
		"example.com/r/a\tfail\treason",
		"gno.land/r/a b\tfail\treason",
		"gno.land/r/a\tfail\t" + strings.Repeat("x", 201),
		"gno.land/r/a\tfail\tbad\x01",
		strings.Repeat(good+"\n", 300) + good,
	}
	for _, b := range bad {
		uassert.AbortsContains(t, cur, "", func() { SubmitForecast(cross(cur), "v1.9.0", commit, 10, 1, b) })
	}
	uassert.AbortsContains(t, cur, "", func() { SubmitForecast(cross(cur), "1.9.0", commit, 10, 1, good) })
	uassert.AbortsContains(t, cur, "", func() { SubmitForecast(cross(cur), "v1.9.0", "abc", 10, 1, good) })
	uassert.AbortsContains(t, cur, "", func() { SubmitForecast(cross(cur), "v1.9.0", commit, 0, 1, good) })
	uassert.AbortsContains(t, cur, "", func() { SubmitForecast(cross(cur), "v1.9.0", commit, 5001, 1, good) })
	uassert.Equal(t, 300, SubmitForecast(cross(cur), "master", commit, 5000, 300, maximalBreaks(300)))
}

func TestForecastHeadlineUsesTheTrueBreakCount(cur realm, t *testing.T) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	two := "gno.land/r/a/one\tfail\tx\ngno.land/r/a/two\tfail\ty"
	Submit(cross(cur), "lang", "v1.9.0", commit2, "go1.27.4", 7, 100, "fresh-bug:1")
	uassert.Equal(t, 2, SubmitForecast(cross(cur), "v1.9.0", commit, 2000, 400, two))
	page := Render("forecast")
	uassert.True(t, strings.Contains(page, "**v1.9.0 breaks 400 of 2000 mainnet realms.**"), page)
	uassert.True(t, strings.Contains(page, "lists the first 2"), page)
	home := Render("")
	uassert.True(t, strings.Contains(home, "**400 of 2000**"), home)
	uassert.True(t, strings.Contains(Render("releases"), "forecast 400 of 2000 realms break"))
	uassert.AbortsContains(t, cur, "broken", func() { SubmitForecast(cross(cur), "v1.9.0", commit, 2000, 1, two) })
	uassert.AbortsContains(t, cur, "broken", func() { SubmitForecast(cross(cur), "v1.9.0", commit, 2000, 2001, two) })
	uassert.AbortsContains(t, cur, "total", func() { SubmitForecast(cross(cur), "v1.9.0", commit, 0, 0, "") })
	uassert.Equal(t, 1, SubmitForecast(cross(cur), "v1.9.0", commit, 5, 1, "gno.land/r/a/one\tfail\tx"))
	uassert.False(t, strings.Contains(Render("forecast"), "lists the first"))
}

func maximalBreaks(n int) string {
	lines := make([]string, n)
	for i := range lines {
		id := strconv.Itoa(i)
		lines[i] = "gno.land/r/" + id + strings.Repeat("a", 200-len("gno.land/r/")-len(id)) + "\trefused\t" + strings.Repeat("x", 200)
	}
	return strings.Join(lines, "\n")
}

func TestSubmitForecastTakesThreeHundredMaximalLinesAndNotOneByteMore(cur realm, t *testing.T) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	text := maximalBreaks(300)
	uassert.Equal(t, 122999, len(text))
	uassert.Equal(t, 300, SubmitForecast(cross(cur), "master", commit, 5000, 300, text))
	uassert.AbortsContains(t, cur, "too long", func() { SubmitForecast(cross(cur), "master", commit, 5000, 300, text+"\n") })
}

func TestSubmitForecastRefusesARepeatedPath(cur realm, t *testing.T) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "repeated", func() {
		SubmitForecast(cross(cur), "v1.9.0", commit, 10, 2, "gno.land/r/a/one\tfail\tx\ngno.land/r/a/one\tfail\ty")
	})
}

func TestSubmitForecastTakesOnlyCanonicalRefs(cur realm, t *testing.T) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, ref := range []string{"v01.9.0", "v1.09.0", "v1.9.00", "v1.9", "v1.9.0.1", "1.9.0", "v1.9.x", "Master", ""} {
		uassert.AbortsContains(t, cur, "ref must be", func() { SubmitForecast(cross(cur), ref, commit, 10, 0, "") })
	}
	for _, ref := range []string{"v1.0.0", "v10.20.30", "master"} {
		uassert.Equal(t, 0, SubmitForecast(cross(cur), ref, commit, 10, 0, ""))
	}
}

func TestSubmitForecastReplacesThePreviousOneForTheRef(cur realm, t *testing.T) {
	seedForecast(cur)
	uassert.Equal(t, 1, SubmitForecast(cross(cur), "v1.9.0", commit2, 300, 1, "gno.land/r/z/only\tfail\tx"))
	page := Render("forecast")
	uassert.True(t, strings.Contains(page, "v1.9.0 breaks 1 of 300 mainnet realms"), page)
	uassert.False(t, strings.Contains(page, "b/two"))
}

func TestForecastPageShowsHeadlineAndMarksNewBreaks(cur realm, t *testing.T) {
	seedForecast(cur)
	home := Render("forecast")
	uassert.Equal(t, navLinks("forecast"), strings.Split(home, "\n")[0])
	uassert.True(t, strings.Contains(home, "# Forecast\n"), home)
	uassert.True(t, strings.Contains(home, "**v1.9.0 breaks 3 of 309 mainnet realms: 1 refuses to deploy, 2 fail a test.**"), home)
	uassert.True(t, strings.Contains(home, "\n## v1.9.0\n"), "the page opens on the release mainnet runs")
	row := "a/one `](/r/a/one) **fail**\\\n  old break"
	uassert.True(t, strings.Contains(home, row), "the row text matches what the page writes")
	testing.SetRealm(testing.NewUserRealm(alice))
	SubmitForecast(cross(cur), "master", commit2, 309, 2, "gno.land/r/a/one\tfail\told break\ngno.land/r/d/four\trefused\tnext only")
	page := Render("forecast/master")
	uassert.True(t, strings.Contains(page, "**master breaks 2 of 309 mainnet realms: 1 refuses to deploy, 1 fails a test.**"), page)
	uassert.True(t, strings.Contains(page, "**refused**, new"), page)
	uassert.True(t, strings.Contains(page, "**fail**, also fails on v1.9.0"), page)
	uassert.True(t, strings.Contains(page, "1 of them are new since v1.9.0."), page)
	uassert.False(t, strings.Contains(page, "b/two"), "one ref at a time")
	uassert.True(t, strings.Contains(home, "\\\n  new \\`tick\\` break"), "the reason is plain text with its backtick escaped")
}

func TestForecastShowsOneRefAtATimeWithLinksToSwitch(cur realm, t *testing.T) {
	seedForecast(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	SubmitForecast(cross(cur), "v1.8.1", commit, 309, 1, "gno.land/r/m/main\tfail\told only")
	SubmitForecast(cross(cur), "master", commit2, 309, 1, "gno.land/r/n/next\tfail\tmaster only")
	uassert.True(t, strings.Contains(Render("forecast"), "\n## master\n"), "the page opens on the newest ref after the one mainnet runs")
	uassert.True(t, strings.Contains(Render(""), "> [!WARNING] master breaks 1 of 309 mainnet realms: 1 fails a test\n"), "the home page leads with master")
	page := Render("forecast/v1.9.0")
	hasLine(t, page, "Ref: [master]("+baseURL+":forecast/master) | **v1.9.0** | [v1.8.1]("+baseURL+":forecast/v1.8.1)")
	hasLine(t, page, "**v1.9.0 breaks 3 of 309 mainnet realms: 1 refuses to deploy, 2 fail a test.**")
	hasLine(t, page, "## v1.9.0")
	uassert.False(t, strings.Contains(page, "m/main"))
	m := Render("forecast/master")
	hasLine(t, m, "Ref: **master** | [v1.9.0]("+baseURL+":forecast/v1.9.0) | [v1.8.1]("+baseURL+":forecast/v1.8.1)")
	hasLine(t, m, "**master breaks 1 of 309 mainnet realms: 1 fails a test.**")
	hasLine(t, m, "## master")
	uassert.True(t, strings.Contains(m, "n/next"))
	uassert.False(t, strings.Contains(m, "m/main"))
	uassert.True(t, strings.Contains(Render("forecast/v1.8.1"), "m/main"))
	uassert.True(t, strings.Contains(Render("forecast/v1.8.1"), "\n## v1.8.1\n"))
	uassert.True(t, strings.Contains(Render("forecast/v7.7.7"), "# Not found"))
	uassert.True(t, strings.Contains(Render("forecast/master/2"), "# Not found"))
}

func TestForecastReasonIsPlainTextWithEveryActiveCharacterEscaped(cur realm, t *testing.T) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	SubmitForecast(cross(cur), "v1.9.0", commit, 10, 1, "gno.land/r/a/one\tfail\t[x](http://e.example) | *b* _c_ `d` <i> # \\ & -")
	page := Render("forecast")
	want := "\\\n  \\[x\\]\\(http://e.example\\) \\| \\*b\\* \\_c\\_ \\`d\\` \\<i\\> \\# \\\\ \\& -\n"
	uassert.True(t, strings.Contains(page, want), page)
	uassert.Equal(t, "\\- x", escapeMarkdown("- x"))
	uassert.Equal(t, "1\\. x", escapeMarkdown("1. x"))
	uassert.Equal(t, "a b c", escapeMarkdown("a\nb\tc"))
}

func TestForecastReasonsAreInertInGnoweb(cur realm, t *testing.T) {
	addr := "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	uassert.Equal(t, "only \\@moul may call this", escapeMarkdown("only @moul may call this"))
	uassert.Equal(t, "\\@alice\\_admin", escapeMarkdown("@alice_admin"))
	uassert.Equal(t, "caller&#32;"+addr+" is not admin", escapeMarkdown("caller "+addr+" is not admin"))
	uassert.Equal(t, "&#32;"+addr+" x", escapeMarkdown(addr+" x"))
	uassert.Equal(t, "\\$x^2\\$", escapeMarkdown("$x^2$"))
	uassert.Equal(t, "\\$\\$y\\$\\$", escapeMarkdown("$$y$$"))
	uassert.Equal(t, "\\- nested item", escapeMarkdown("  - nested item"))
	uassert.Equal(t, "1\\. ordered", escapeMarkdown("  1. ordered"))
	uassert.Equal(t, "a b", escapeMarkdown("   a b  "))
}

func TestForecastShowsAStoredReasonAsIsWithNoCutMarkOfItsOwn(cur realm, t *testing.T) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	full := strings.Repeat("word ", 38) + strings.Repeat("x", maxBreakReason-190)
	uassert.Equal(t, maxBreakReason, len(full))
	uassert.Equal(t, full, escapeMarkdown(full))
	SubmitForecast(cross(cur), "v1.9.0", commit, 10, 1, "gno.land/r/a/one\tfail\t"+full)
	uassert.True(t, strings.Contains(Render("forecast"), full+"\n"), Render("forecast"))
	cut := strings.Repeat("word ", 38) + "word..."
	SubmitForecast(cross(cur), "v1.9.0", commit, 10, 1, "gno.land/r/a/one\tfail\t"+cut)
	uassert.True(t, strings.Contains(Render("forecast"), "word...\n"), Render("forecast"))
	uassert.False(t, strings.Contains(Render("forecast"), "......"))
}

func TestForecastReasonOfOnlySpacesLeavesNoStrayBackslash(cur realm, t *testing.T) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	SubmitForecast(cross(cur), "v1.9.0", commit, 10, 1, "gno.land/r/a/one\tfail\t   ")
	page := Render("forecast")
	uassert.True(t, strings.Contains(page, "**fail**\n"), page)
	uassert.False(t, strings.Contains(page, "**fail**\\"), page)
}

func TestForecastRowsUseACodeSpanForThePath(cur realm, t *testing.T) {
	seedForecast(cur)
	uassert.True(t, strings.Contains(Render("forecast"), "- [` gno.land/r/c/three `](/r/c/three) **fail**\\\n  boom"))
}

func TestForecastPagesHoldTwentyFiveRows(cur realm, t *testing.T) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	lines := []string{}
	for i := 0; i < 60; i++ {
		lines = append(lines, "gno.land/r/p/r"+strconv.Itoa(i)+"\tfail\tx")
	}
	uassert.Equal(t, 60, SubmitForecast(cross(cur), "v1.9.0", commit, 100, 60, strings.Join(lines, "\n")))
	n := 0
	for p := 1; p <= 3; p++ {
		n += strings.Count(Render("forecast/"+strconv.Itoa(p)), "\n- [")
	}
	uassert.Equal(t, 60, n)
	for p, want := range []int{25, 25, 10} {
		uassert.Equal(t, want, strings.Count(Render("forecast/"+strconv.Itoa(p+1)), "\n- ["))
	}
	uassert.True(t, strings.Contains(Render("forecast/2"), "## All breaks (page 2 of 3)"))
	uassert.True(t, strings.Contains(Render("forecast/v1.9.0/3"), "Page 3 of 3."))
	uassert.True(t, strings.Contains(Render("forecast"), baseURL+":forecast/v1.9.0/2)"))
	uassert.True(t, strings.Contains(Render("forecast/4"), "# Not found"))
}

func TestForecastIsNotFoundBeyondPageOneWhenEmpty(cur realm, t *testing.T) {
	seed(cur)
	uassert.True(t, strings.Contains(Render("forecast"), "No forecast has been submitted yet."))
	uassert.True(t, strings.Contains(Render("forecast/2"), "# Not found"))
}

func TestForecastShowsOnReleaseAndReleasesPages(cur realm, t *testing.T) {
	seedForecast(cur)
	uassert.True(t, strings.Contains(Render("release/v1.9.0"), "- forecast: v1.9.0 breaks 3 of 309 mainnet realms: 1 refuses to deploy, 2 fail a test."))
	uassert.True(t, strings.Contains(Render("releases"), "forecast 3 of 309 realms break"))
}

func seedRoots(cur realm, t *testing.T) {
	seedForecast(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	breaks := "gno.land/r/a/one\trefused\tdep gno.land/p/core/base: builtin identifiers cannot be shadowed: address\n" +
		"gno.land/r/a/two\trefused\tdep gno.land/p/core/base: builtin identifiers cannot be shadowed: address\n" +
		"gno.land/r/b/solo\tfail\tboom\n" +
		"gno.land/r/c/aaa\trefused\tdep gno.land/r/c/aaa: x\n" +
		"gno.land/r/d/odd\trefused\tdep bad|pkg: y\n" +
		"gno.land/r/core/in\tfail\tdep gno.land/p/core/base: later reason"
	uassert.Equal(t, 6, SubmitForecast(cross(cur), "v1.9.0", commit2, 309, 6, breaks))
}

func TestForecastGroupsBreaksByRootPackage(cur realm, t *testing.T) {
	seedRoots(cur, t)
	page := Render("forecast")
	rows := []string{
		"| ` gno.land/p/core/base ` | builtin identifiers cannot be shadowed: address | 3 |",
		"| ` gno.land/r/b/solo ` | boom | 1 |",
		"| ` gno.land/r/c/aaa ` | x | 1 |",
		"| ` gno.land/r/d/odd ` | dep bad\\|pkg: y | 1 |",
	}
	last := -1
	for _, row := range rows {
		at := strings.Index(page, row)
		uassert.True(t, at > last, "root row out of order or missing: "+row)
		last = at
	}
	uassert.True(t, strings.Index(page, "## Root causes") < strings.Index(page, "## All breaks"))
	uassert.True(t, strings.Contains(page, "| Root package | Reason | Realms broken |"))
	uassert.True(t, strings.Contains(page, "4 packages cause these breaks"), page)
}

func TestForecastRootRowsCarryNoLink(cur realm, t *testing.T) {
	seedRoots(cur, t)
	page := Render("forecast")
	uassert.False(t, strings.Contains(page, "A root links"), page)
	uassert.False(t, strings.Contains(page, "| [` gno.land/p/core/base `]"), page)
}

func TestForecastRootCountVerbAgreesWithTheCount(cur realm, t *testing.T) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	SubmitForecast(cross(cur), "v1.9.0", commit, 200, 1, "gno.land/r/p/one\tfail\tx")
	uassert.True(t, strings.Contains(Render("forecast"), "1 package causes these breaks"))
	SubmitForecast(cross(cur), "v1.9.0", commit, 200, 2, "gno.land/r/p/one\tfail\tx\ngno.land/r/p/two\tfail\ty")
	uassert.True(t, strings.Contains(Render("forecast"), "2 packages cause these breaks"))
}

func TestForecastRootTableIsCapped(cur realm, t *testing.T) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	lines := []string{}
	for i := 0; i < 120; i++ {
		lines = append(lines, "gno.land/r/p/r"+strconv.Itoa(i)+"\tfail\tx")
	}
	SubmitForecast(cross(cur), "v1.9.0", commit, 200, 120, strings.Join(lines, "\n"))
	page := Render("forecast")
	uassert.Equal(t, maxRootRows, strings.Count(page, "\n| ` gno.land/r/p/"))
	uassert.True(t, strings.Contains(page, "And 20 more roots."), page)
}

func TestForecastHeadlineAndRunLineSplitRefusalsFromTestFailures(cur realm, t *testing.T) {
	seedForecast(cur)
	page := Render("forecast")
	uassert.True(t, strings.Contains(page, "3 break (1 refuses to deploy, 2 fail a test)."), page)
	testing.SetRealm(testing.NewUserRealm(alice))
	SubmitForecast(cross(cur), "v1.9.0", commit2, 20, 3, "gno.land/r/a/a\trefused\tx\ngno.land/r/a/b\trefused\tx\ngno.land/r/a/c\tfail\tx")
	uassert.True(t, strings.Contains(Render("forecast"), "v1.9.0 breaks 3 of 20 mainnet realms: 2 refuse to deploy, 1 fails a test."))
	SubmitForecast(cross(cur), "v1.9.0", commit2, 20, 2, "gno.land/r/a/a\trefused\tx\ngno.land/r/a/b\trefused\tx")
	uassert.True(t, strings.Contains(Render("forecast"), "v1.9.0 breaks 2 of 20 mainnet realms: 2 refuse to deploy."))
}

func TestForecastOwnerListsOnlyBreaksUnderTheNamespace(cur realm, t *testing.T) {
	seedRoots(cur, t)
	page := Render("forecast/v1.9.0/owner/a")
	uassert.Equal(t, navLinks("forecast"), strings.Split(page, "\n")[0])
	uassert.True(t, strings.Contains(page, "## Breaks under ` gno.land/r/a/ `"), page)
	uassert.True(t, strings.Contains(page, "gno.land/r/a/one"))
	uassert.True(t, strings.Contains(page, "gno.land/r/a/two"))
	uassert.False(t, strings.Contains(page, "gno.land/r/b/solo"))
	uassert.False(t, strings.Contains(page, "gno.land/r/core/in"))
	uassert.True(t, strings.Contains(page, "[All breaks on v1.9.0]("+baseURL+":forecast/v1.9.0)"))
	uassert.False(t, strings.Contains(Render("forecast/v1.9.0/owner/co"), "gno.land/r/core/in"), "a namespace is not a prefix match")
	uassert.True(t, strings.Contains(Render("forecast/v1.9.0/owner/nobody"), "None of the listed breaks are under that namespace."))
}

func TestForecastPageOneLinksTheOwnerRouteWithAnExample(cur realm, t *testing.T) {
	seedRoots(cur, t)
	page := Render("forecast")
	uassert.True(t, strings.Contains(page, "Find your realm: open ` :forecast/v1.9.0/owner/<namespace> `"), page)
	uassert.True(t, strings.Contains(page, "For example, [core]("+baseURL+":forecast/v1.9.0/owner/core)."), page)
}

func TestForecastLaterPagesKeepHeadlineRunLineAndMenu(cur realm, t *testing.T) {
	seed(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	lines := []string{}
	for i := 0; i < 60; i++ {
		lines = append(lines, "gno.land/r/p/r"+strconv.Itoa(i)+"\tfail\tx")
	}
	SubmitForecast(cross(cur), "v1.9.0", commit, 100, 60, strings.Join(lines, "\n"))
	page := Render("forecast/v1.9.0/2")
	uassert.True(t, strings.Contains(page, "**v1.9.0 breaks 60 of 100 mainnet realms: 60 fail a test.**"), page)
	uassert.True(t, strings.Contains(page, "Checked 100 realms at block"), page)
	uassert.True(t, strings.Contains(page, "Ref: **v1.9.0**"), page)
	uassert.True(t, strings.Contains(page, "## All breaks (page 2 of 3)"), page)
	uassert.False(t, strings.Contains(page, "## Root causes"))
}

func TestForecastNotFoundPagesSayWhatIsMissingAndLinkBack(cur realm, t *testing.T) {
	seedForecast(cur)
	for p, want := range map[string]string{
		"forecast/v7.7.7":           "No forecast exists for that ref.",
		"forecast/x":                "No forecast has that ref.",
		"forecast/v1.9.0/9":         "The forecast for that ref has 1 page.",
		"forecast/v1.9.0/x":         "That is not a page number.",
		"forecast/v1.9.0/owner/a%b": "That is not a namespace.",
		"forecast/v7.7.7/owner/a":   "No forecast exists for that ref.",
		"forecast/9":                "The forecast for that ref has 1 page.",
	} {
		page := Render(p)
		uassert.True(t, strings.Contains(page, want), p+": "+page)
		uassert.True(t, strings.Contains(page, "[Forecast]("+baseURL+":forecast)"), p)
	}
}

func TestAboutNamesOnlyTheForecastsItStores(cur realm, t *testing.T) {
	seed(cur)
	uassert.True(t, strings.Contains(Render("about"), "None is stored yet."))
	seedForecast(cur)
	page := Render("about")
	uassert.True(t, strings.Contains(page, "Stored for v1.9.0."), page)
	uassert.False(t, strings.Contains(page, "master"))
}

func TestHomeCountsThreeFiledBugs(cur realm, t *testing.T) {
	seed(cur)
	page := Render("")
	uassert.True(t, strings.Contains(page, "**3 Gno bugs filed**"))
	uassert.True(t, strings.Contains(page, "a new trigger for [#5694]"))
}
