package realmledger

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestRenderEmptyIndex(t *testing.T) {
	projects = nil
	out := Render("")
	uassert.True(t, strings.Contains(out, "No projects yet"), "empty state")
	uassert.True(t, strings.Contains(out, "0 projects"), "count")
	uassert.True(t, strings.Contains(out, "Claims are not verified"), "trust warning on every page")
}

func TestRenderIndexPaginationAndLatestVersion(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 0; i < 11; i++ {
		Register(cross(cur), "Project "+strconv.Itoa(i))
	}
	Publish(cross(cur), 1, "v1", okPath, okSource, "first")
	Publish(cross(cur), 1, "v2", okPath, okSource, "second")
	first, second := Render("0"), Render("1")
	uassert.True(t, strings.Contains(first, "11 projects"), "total count")
	uassert.True(t, strings.Contains(first, "latest `v2`"), "latest version shown")
	uassert.True(t, strings.Contains(first, "Next page") && !strings.Contains(first, "Previous page"), "first page links forward only")
	uassert.False(t, strings.Contains(first, "`Project 10`"), "eleventh project is on page two")
	uassert.True(t, strings.Contains(second, "`Project 10`") && strings.Contains(second, "Previous page") && !strings.Contains(second, "Next page"), "second page links back only")
	uassert.True(t, strings.Contains(Render("2"), "Page not found"), "past the last page")
}

func TestRenderProjectHistoryPagination(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "history")
	for i := 1; i <= 6; i++ {
		Publish(cross(cur), id, "v"+strconv.Itoa(i), okPath, okSource, "release")
	}
	newest, oldest := Render("project/1"), Render("project/1/1")
	uassert.True(t, strings.Contains(newest, "6 notices"), "plural count")
	uassert.True(t, strings.Contains(newest, "`v6`") && !strings.Contains(newest, "`v1`"), "newest first, five per page")
	uassert.True(t, strings.Contains(newest, "Older notices") && !strings.Contains(newest, "Newer notices"), "first page links to older")
	uassert.True(t, strings.Contains(oldest, "`v1`") && !strings.Contains(oldest, "`v2`"), "second page holds the oldest")
	uassert.True(t, strings.Contains(oldest, "Newer notices") && !strings.Contains(oldest, "Older notices"), "second page links to newer")
	uassert.True(t, strings.Contains(Render("project/1/2"), "Page not found"), "past the last history page")
}

func TestRenderSingularCounts(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "single")
	uassert.True(t, strings.Contains(Render(""), "1 project ·"), "index singular")
	uassert.True(t, strings.Contains(Render("project/1"), "No notices yet"), "empty history")
	Publish(cross(cur), id, "v1", okPath, okSource, "only")
	out := Render("project/1")
	uassert.True(t, strings.Contains(out, "1 notice") && !strings.Contains(out, "1 notices"), "project singular")
}

func TestRenderNoticeDetail(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "detail")
	Publish(cross(cur), id, "v1", okPath, okSource, "First release")
	out := Render("notice/1/1")
	for _, want := range []string{"First release", "(/r/example/app)", okSource, "do not prove ownership", "Project history", alice.String()} {
		uassert.True(t, strings.Contains(out, want), "notice page contains "+want)
	}
	uassert.False(t, strings.Contains(out, "testnets.gno.land"), "links are relative, not tied to one host")
}

func TestRenderNotFound(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "one")
	Publish(cross(cur), id, "v1", okPath, okSource, "only notice")
	for _, path := range []string{"-1", "50", "garbage", "/", "project/", "project/0", "project/2", "project/1/-1", "project/1/1", "project/1/10", "project/1/0/extra", "notice/1", "notice/1/0", "notice/1/-1", "notice/1/2", "notice/1/x", "notice/1/1/extra", "notice/2/1"} {
		uassert.True(t, strings.Contains(Render(path), "not found"), "path not found: "+path)
	}
}

func TestRenderKeepsPublisherTextInCodeSpans(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	name := "<b>x</b> [link](https://evil.example) # heading"
	id := Register(cross(cur), name)
	Publish(cross(cur), id, "<v>", okPath, okSource, "<script>alert(1)</script> **bold** [a](b)")
	for _, path := range []string{"", "project/1", "notice/1/1"} {
		out := Render(path)
		uassert.True(t, strings.Contains(out, "`"+name+"`"), "name is a code span on "+path)
	}
	out := Render("notice/1/1")
	uassert.True(t, strings.Contains(out, "`<script>alert(1)</script> **bold** [a](b)`"), "note is a code span")
	uassert.True(t, strings.Contains(out, "`<v>`"), "version is a code span")
}
