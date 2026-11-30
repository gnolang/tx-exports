package lineage

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const (
	fpA = "sf1:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	fpB = "sf1:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	fpC = "sf1:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

// testing.SetRealm applies to the calling frame, so it is called inline.

func TestDeclareFromRealm(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/bob/dice2"))
	Declare(cross(cur), "gno.land/r/alice/dice", "house edge 2% -> 3%")
	uassert.True(t, IsDeclared("gno.land/r/bob/dice2", "gno.land/r/alice/dice"))
	st, n := Status("gno.land/r/bob/dice2", "gno.land/r/alice/dice")
	uassert.Equal(t, "declared", st)
	uassert.Equal(t, 0, n)
	uassert.Equal(t, "gno.land/r/alice/dice", Parents("gno.land/r/bob/dice2")[0])
	uassert.Equal(t, "gno.land/r/bob/dice2", Children("gno.land/r/alice/dice")[0])
}

func TestDeclareRejectsAccountsAndScripts(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "only a deployed realm", func() {
		Declare(cross(cur), "gno.land/r/alice/dice", "")
	})
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/bob/self"))
	uassert.AbortsContains(t, cur, "cannot derive from itself", func() {
		Declare(cross(cur), "gno.land/r/bob/self", "")
	})
	for _, bad := range []string{"", "gno.land/r/", "example.com/r/x", "gno.land/r/Bob/x", "gno.land/r/x/../y", "gno.land/r/x)(javascript"} {
		testing.SetRealm(testing.NewCodeRealm("gno.land/r/bob/bad"))
		uassert.AbortsContains(t, cur, "invalid package path", func() {
			Declare(cross(cur), bad, "")
		})
	}
}

func TestObserveAgreeAndDispute(cur realm, t *testing.T) {
	child, parent := "gno.land/r/carl/dice3", "gno.land/r/alice/dice"
	testing.SetRealm(testing.NewUserRealm(alice))
	Observe(cross(cur), child, parent, fpB, fpA, 9600, 1, 1, "const Edge: 2 to 9|`g1evil` <b>")
	testing.SetRealm(testing.NewUserRealm(bob))
	Observe(cross(cur), child, parent, fpB, fpA, 9600, 1, 1, "")
	st, n := Status(child, parent)
	uassert.Equal(t, "observed", st)
	uassert.Equal(t, 2, n)
	fp, readers, disputed := FingerprintOf(child)
	uassert.Equal(t, fpB, fp)
	uassert.Equal(t, 2, readers)
	uassert.False(t, disputed)

	// A third reader reports a different child fingerprint.
	testing.SetRealm(testing.NewUserRealm(carol))
	Observe(cross(cur), child, parent, fpC, fpA, 9000, 3, 1, "")
	st, _ = Status(child, parent)
	uassert.Equal(t, "disputed", st)
	_, _, disputed = FingerprintOf(child)
	uassert.True(t, disputed)

	// Carol corrects herself: her old claim is replaced, not added.
	Observe(cross(cur), child, parent, fpB, fpA, 9600, 1, 1, "")
	st, n = Status(child, parent)
	uassert.Equal(t, "observed", st)
	uassert.Equal(t, 3, n)
	_, readers, disputed = FingerprintOf(child)
	uassert.False(t, disputed)
	uassert.Equal(t, 3, readers)
	uassert.Equal(t, 0, len(SameSource(fpC)))

	// Notable text is stripped of characters that could break out of a code span.
	page := Render(child)
	uassert.True(t, strings.Contains(page, "`const Edge: 2 to 9`"), page)
	uassert.True(t, strings.Contains(page, "`g1evil b`"), page)
	uassert.False(t, strings.Contains(page, "<b>"), page)
	uassert.True(t, strings.Contains(page, "96.0% of the parent kept"), page)
	uassert.True(t, strings.Contains(page, "not declared by the realm"), page)
}

func TestObserveRejects(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/relay"))
	uassert.AbortsContains(t, cur, "signed by an account", func() {
		Observe(cross(cur), "gno.land/r/x/a", "gno.land/r/x/b", fpA, fpB, 0, 0, 0, "")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "invalid fingerprint", func() {
		Observe(cross(cur), "gno.land/r/x/a", "gno.land/r/x/b", "sha256:00", fpB, 0, 0, 0, "")
	})
	uassert.AbortsContains(t, cur, "invalid diff numbers", func() {
		Observe(cross(cur), "gno.land/r/x/a", "gno.land/r/x/b", fpA, fpB, 10001, 0, 0, "")
	})
}

func TestCopyAndSameSource(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	Observe(cross(cur), "gno.land/r/dan/tavern", "gno.land/r/eve/tavern", fpC, fpC, 10000, 0, 0, "")
	st, _ := Status("gno.land/r/dan/tavern", "gno.land/r/eve/tavern")
	uassert.Equal(t, "copy", st)
	same := SameSource(fpC)
	uassert.Equal(t, 2, len(same))
	page := Render("gno.land/r/dan/tavern")
	uassert.True(t, strings.Contains(page, "Same source as"), page)
	uassert.True(t, strings.Contains(page, "/r/eve/tavern"), page)
}

func TestParentLimit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, p := range []string{"gno.land/r/p/one", "gno.land/r/p/two", "gno.land/r/p/three"} {
		Observe(cross(cur), "gno.land/r/many/kid", p, fpA, fpB, 5000, 1, 1, "")
	}
	uassert.AbortsContains(t, cur, "at most 3", func() {
		Observe(cross(cur), "gno.land/r/many/kid", "gno.land/r/p/four", fpA, fpB, 5000, 1, 1, "")
	})
}

func TestRenderHome(cur realm, t *testing.T) {
	page := Render("")
	uassert.True(t, strings.Contains(page, "# Stemma"), page)
	uassert.True(t, strings.Contains(page, "/r/bob/dice2"), page)
	uassert.True(t, strings.Contains(page, "stemma diff"), page)
	uassert.True(t, strings.Contains(page, `import lineage "gno.land/r/g1245z2040e30jx70d3t0e8ufycvxjmuz3mj9lle/stemma/lineage/v2"`), page)
	uassert.True(t, strings.Contains(Render("r/bob/dice2"), "declared by the realm"), "short path")
}
