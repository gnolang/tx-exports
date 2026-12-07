package taverntales

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

func reset() {
	tales = nil
	created = 0
	bards = avl.NewTree()
}

func TestStoryFlow(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := StartTale(cross(cur), "The Dragon Who Ran a Tavern", "Once upon a time, a dragon poured the ale.")
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, TaleCount())
	uassert.Equal(t, 1, LineCount(id))

	// alice cannot write twice in a row
	uassert.AbortsWithMessage(t, cur, ErrSameTeller, func() {
		AddLine(cross(cur), id, "And then I wrote again.")
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	AddLine(cross(cur), id, "Nobody complained about the fire service.")
	uassert.Equal(t, 2, LineCount(id))

	testing.SetRealm(testing.NewUserRealm(alice))
	AddLine(cross(cur), id, "Until the gnomes arrived.")
	uassert.Equal(t, 3, LineCount(id))
	uassert.Equal(t, 2, LinesBy(alice))
	uassert.Equal(t, 1, LinesBy(bob))
	uassert.Equal(t, 0, LinesBy(carol))
}

func TestValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrEmptyTitle, func() {
		StartTale(cross(cur), "   ", "hello")
	})
	uassert.AbortsWithMessage(t, cur, ErrTitleTooLong, func() {
		StartTale(cross(cur), strings.Repeat("a", MaxTitleLen+1), "hello")
	})
	uassert.AbortsWithMessage(t, cur, ErrEmptyLine, func() {
		StartTale(cross(cur), "ok", "\n\n")
	})
	uassert.AbortsWithMessage(t, cur, ErrLineTooLong, func() {
		StartTale(cross(cur), "ok", strings.Repeat("x", MaxLineLen+1))
	})
	uassert.AbortsWithMessage(t, cur, ErrNoSuchTale, func() {
		AddLine(cross(cur), 42, "hello")
	})
	uassert.AbortsWithMessage(t, cur, ErrNoSuchTale, func() {
		Cheer(cross(cur), 0)
	})
}

func TestFinishAndCheer(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := StartTale(cross(cur), "Short Saga", "Line one.")
	who := []address{bob, alice}
	for i := 1; i < MaxLines; i++ {
		testing.SetRealm(testing.NewUserRealm(who[(i-1)%2]))
		AddLine(cross(cur), id, "Another line.")
	}
	uassert.Equal(t, MaxLines, LineCount(id))
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, ErrTaleFinished, func() {
		AddLine(cross(cur), id, "Too late.")
	})

	Cheer(cross(cur), id)
	uassert.Equal(t, 1, CheerCount(id))
	uassert.AbortsWithMessage(t, cur, ErrAlreadyCheered, func() {
		Cheer(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	Cheer(cross(cur), id)
	uassert.Equal(t, 2, CheerCount(id))
}

func TestRender(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "The tavern is quiet"))

	testing.SetRealm(testing.NewUserRealm(alice))
	id := StartTale(cross(cur), "A *bold* [link](x)", "Hello <script>alert(1)</script> tavern")
	home := Render("")
	uassert.True(t, strings.Contains(home, "Tales being told"))
	uassert.True(t, strings.Contains(home, `A \*bold\* \[link\]\(x\)`))

	page := Render("tale/1")
	uassert.True(t, strings.Contains(page, "&lt;script"))
	uassert.False(t, strings.Contains(page, "<script"))
	uassert.True(t, strings.Contains(page, "func=AddLine&id=1"))
	uassert.True(t, strings.Contains(page, "func=Cheer&id=1"))

	bard := Render("bard/" + alice.String())
	uassert.True(t, strings.Contains(bard, "Hello"))
	uassert.True(t, strings.Contains(Render("tale/99"), "Tale not found"))
	uassert.True(t, strings.Contains(Render("nope"), "Not found"))
	_ = id
}

func TestEscape(t *testing.T) {
	uassert.Equal(t, `\# hi \_there\_`, escape("# hi _there_"))
	uassert.Equal(t, "a &amp; b &lt;c", escape("a & b <c"))
}
