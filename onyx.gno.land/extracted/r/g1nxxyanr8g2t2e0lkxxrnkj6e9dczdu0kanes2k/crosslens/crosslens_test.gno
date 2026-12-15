package crosslens

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

const (
	target = "gno.land/r/demo/counter"
	hash   = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

func TestSubmitAndReplace(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	SubmitReport(cross(cur), target, hash, 5, 4, 3, 1, 1, 9, 10)
	SubmitReport(cross(cur), target, hash, 5, 4, 3, 1, 0, 10, 10)

	uassert.Equal(t, 1, Size(), "a resubmission replaces the old report")
	got := GetReport(target, alice)
	urequire.True(t, strings.Contains(got, `"open":0,"passed":10,"total":10}`), got)
	uassert.Equal(t, "", GetReport(target, bob))
}

func TestReportsBelongToTheirSubmitter(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	SubmitReport(cross(cur), target, hash, 1, 1, 1, 0, 1, 0, 2)
	uassert.True(t, strings.Contains(GetReport(target, alice), `"passed":10`), "bob must not overwrite alice")
	uassert.Equal(t, 2, Size())

	RemoveReport(cross(cur), target)
	uassert.Equal(t, 1, Size(), "bob removes only his own report")
	uassert.AbortsWithMessage(t, cur, "no report by this address", func() {
		RemoveReport(cross(cur), target)
	})
	uassert.True(t, GetReport(target, alice) != "")
}

func TestRejectsBadInput(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	before := Size()
	for _, tc := range []struct {
		msg, target, hash string
		functions, passed int
	}{
		{"target must start with gno.land/r/ or gno.land/p/", "evil.com/r/a/b", hash, 1, 0},
		{"target must be a full package path", "gno.land/r/a", hash, 1, 0},
		{"target has an empty path element", "gno.land/r//b", hash, 1, 0},
		{"target has an invalid character", "gno.land/r/a/b](http:x)", hash, 1, 0},
		{"target too long", "gno.land/r/a/" + strings.Repeat("b", 200), hash, 1, 0},
		{"source hash must be 64 hex characters", target, "abc", 1, 0},
		{"source hash must be lowercase hex", target, strings.Repeat("Z", 64), 1, 0},
		{"count out of range", target, hash, -1, 0},
		{"a function count exceeds the number of functions", target, hash, 0, 0},
		{"passed exceeds total", target, hash, 1, 2},
	} {
		uassert.AbortsWithMessage(t, cur, tc.msg, func() {
			SubmitReport(cross(cur), tc.target, tc.hash, tc.functions, 1, 0, 0, 0, tc.passed, 1)
		})
	}
	uassert.Equal(t, before, Size())
}

func TestRender(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	own := "gno.land/r/" + alice.String() + "/vault"
	SubmitReport(cross(cur), own, hash, 2, 2, 2, 1, 2, 3, 4)

	home := Render("")
	uassert.True(t, strings.Contains(home, "⚠️ 2 | ❌ 3/4 | package author"), home)
	uassert.True(t, strings.Contains(home, "✅ 10/10 | third party "), home)
	uassert.True(t, strings.Contains(home, "(/r/g1nxxyanr8g2t2e0lkxxrnkj6e9dczdu0kanes2k/crosslens:"+own+")"), "links point at this realm")
	uassert.True(t, strings.Index(home, own) < strings.Index(home, target), "newest first")

	page := Render(own)
	uassert.True(t, strings.Contains(page, hash), page)
	uassert.False(t, strings.Contains(page, target), "only the requested package")

	// The path is untrusted: an unknown one is never echoed back.
	uassert.False(t, strings.Contains(Render("[x](http://evil)"), "evil"))
	uassert.True(t, strings.HasPrefix(Render("page/zero"), "# Page not found"))
}

func TestPagination(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 0; i < pageSize; i++ {
		SubmitReport(cross(cur), "gno.land/p/demo/pkg"+strings.Repeat("x", i), hash, 1, 0, 0, 0, 0, 0, 0)
	}
	uassert.True(t, strings.Contains(Render(""), ":page/2"))
	uassert.True(t, strings.Contains(Render("page/2"), target), "oldest report is on the last page")
	uassert.False(t, strings.Contains(Render("page/2"), "Older"))
}
