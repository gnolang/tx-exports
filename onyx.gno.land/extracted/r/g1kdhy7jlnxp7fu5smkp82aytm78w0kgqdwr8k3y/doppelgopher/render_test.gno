package doppelgopher

import (
	"encoding/base64"
	"strings"
	"testing"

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
	SetBucket(cross(cur), "map-order", "Map iteration order differs", "intended", 0, snippet, "a b", "b a")
	SetBucket(cross(cur), "slice-cap", "Append growth differs", "known", 4242, "prog", "cap=4", "cap=8")
	SetBucket(cross(cur), "fresh-bug", "Fresh bug", "new", 0, "prog", "1", "2")

	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "lang", "v1.7.1", commit, "go1.26.0", 1, 100, "map-order:5;slice-cap:10")
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 2, 100, "map-order:9")
	Submit(cross(cur), "lang", "v1.8.1", commit2, "go1.27.4", 3, 100, "fresh-bug:2;map-order:5;slice-cap:3;zero-day:1")
	Submit(cross(cur), "persist", "v1.8.1", commit2, "", 4, 50, "")
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), "lang", "v1.8.1", commit, "go1.27.4", 5, 100, "slice-cap:99")
	Submit(cross(cur), "lang", "v1.9.0", commit, "go1.27.4", 6, 100, "slice-cap:50")
}

func hasLine(t *testing.T, page, line string) {
	t.Helper()
	uassert.True(t, strings.Contains("\n"+page, "\n"+line+"\n"), "missing line: "+line)
}

func TestHomeShowsLatestOfficialRunPerModeAndRelease(cur realm, t *testing.T) {
	seed(cur)
	page := Render("")
	hasLine(t, page, "| lang | [v1.8.1]("+baseURL+":release/v1.8.1) | 22222222 | 100 | 4 | 1 | 1 | 1 | 1 |")
	hasLine(t, page, "| persist | [v1.8.1]("+baseURL+":release/v1.8.1) | 22222222 | 50 | 0 | 0 | 0 | 0 | 0 |")
	hasLine(t, page, "| lang | [v1.7.1]("+baseURL+":release/v1.7.1) | 01234567 | 100 | 2 | 0 | 1 | 1 | 0 |")
	uassert.False(t, strings.Contains(page, "v1.9.0"), "a release with only other runners must not appear")
	hasLine(t, page, "Official runner: ["+alice.String()+"]("+baseURL+":runner/"+alice.String()+")")
	hasLine(t, page, "6 runs from 2 runners are stored.")
}

func TestHomeWithoutOfficialRunner(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No official runner is set yet."))
}

func TestReleasePageListsBucketsWithVerdictAndIssue(cur realm, t *testing.T) {
	seed(cur)
	page := Render("release/v1.8.1")
	hasLine(t, page, "# Gno release v1.8.1")
	hasLine(t, page, "Run 3, commit "+commit2+", seed 3, 100 cases, Go go1.27.4")
	hasLine(t, page, "| [fresh-bug]("+baseURL+":bucket/fresh-bug) | new | - | 2 | Fresh bug |")
	hasLine(t, page, "| [map-order]("+baseURL+":bucket/map-order) | intended | - | 5 | Map iteration order differs |")
	hasLine(t, page, "| [slice-cap]("+baseURL+":bucket/slice-cap) | known | [#4242](https://github.com/gnolang/gno/issues/4242) | 3 | Append growth differs |")
	hasLine(t, page, "| [zero-day]("+baseURL+":bucket/zero-day) | uncatalogued | - | 1 |  |")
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
	uassert.True(t, strings.Contains(svg, "<polyline class=\"ln\" points=\"48,44 616,179\"/>"), svg)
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
	hasLine(t, page, "| 6 | lang | v1.9.0 | 01234567 | 6 | 100 | 1 |")
	hasLine(t, page, "| 5 | lang | v1.8.1 | 01234567 | 5 | 100 | 1 |")
	uassert.True(t, strings.Index(page, "| 6 |") < strings.Index(page, "| 5 |"))
	uassert.False(t, strings.Contains(page, "| 3 |"), "another runner's run must not appear")
	uassert.False(t, strings.Contains(page, "official runner"))
	uassert.True(t, strings.Contains(Render("runner/"+alice.String()), "This is the official runner."))
	uassert.True(t, strings.Contains(Render("runner/"+carol.String()), "No runs from this address."))
}

func TestUnknownPagesAreNotFoundAndNeverEchoed(cur realm, t *testing.T) {
	seed(cur)
	for _, p := range []string{"nothing", "release/<script>", "bucket/Bad_Id", "bucket/never-seen", "runner/nope"} {
		page := Render(p)
		uassert.True(t, strings.HasPrefix(page, "# Not found"), p)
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
	uassert.True(t, strings.Contains(Render(""), "| lang | [v1.8.1]"))
}

// The gate runs this package at a second path too, so a link hard-coded to
// one path fails there.
func TestEveryLinkUsesTheDeployedPath(cur realm, t *testing.T) {
	seed(cur)
	uassert.Equal(t, ownBase(cross(cur)), baseURL)
	pages := []string{"", "release/v1.8.1", "bucket/slice-cap", "bucket/zero-day", "runner/" + alice.String(), "nope"}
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
	hasLine(t, Render("release/v1.8.1"), "Run 4, commit "+commit2+", seed 4, 50 cases")
}

func TestRunnerPageShowsFiftyNewestRuns(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(bob))
	for i := 1; i <= 51; i++ {
		Submit(cross(cur), "lang", "v1", commit, "", 1, 10, "")
	}
	page := Render("runner/" + bob.String())
	uassert.Equal(t, 50, strings.Count(page, "| lang |"))
	hasLine(t, page, "| 51 | lang | v1 | 01234567 | 1 | 10 | 0 |")
	hasLine(t, page, "| 2 | lang | v1 | 01234567 | 1 | 10 | 0 |")
	uassert.False(t, strings.Contains(page, "\n| 1 | lang"))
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
