package apprentice

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/ufmt/v0"
)

const me = "g1m7yapmpyz7qe6yvwpxjks4nfuhu7fx52s82787"

func goodSplit(total, guests int) int { return (total + guests - 1) / guests }

func TestFullCourse(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")

	// Lesson 1, from a wallet.
	testing.SetRealm(testing.NewUserRealm(alice))
	Enroll(cross(cur), "alice")
	uassert.True(t, HasPassed(alice, 1))
	uassert.Equal(t, "Apprentice", Rank(alice))

	// Lesson 2, from alice's own realm.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/" + alice.String() + "/stall/v0"))
	OpenStall(cross(cur))
	uassert.True(t, HasPassed(alice, 2))
	uassert.Equal(t, "Journeyman", Rank(alice))

	// Lesson 3, a correct function.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/" + alice.String() + "/measure/v0"))
	msg := Pour(cross(cur), goodSplit)
	uassert.True(t, HasPassed(alice, 3), msg)

	// Lesson 4, the right recipe.
	testing.SetRealm(testing.NewUserRealm(alice))
	Taste(cross(cur), Recipe(Ticket(alice)))
	uassert.Equal(t, "Master", Rank(alice))
	uassert.Equal(t, 4, PassedCount(alice))

	learnerCount, graduateCount, _ := Stats()
	uassert.Equal(t, 1, learnerCount)
	uassert.Equal(t, 1, graduateCount)

	out := Render("u/" + alice.String())
	uassert.True(t, strings.Contains(out, "Master"))
	uassert.True(t, strings.Contains(out, "data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(Render("class"), "alice"))
}

func TestWrongSplitIsRecordedNotRejected(cur realm, t *testing.T) {
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/" + bob.String() + "/measure/v0"))
	// Rounds down instead of up: right for 100/4, wrong for 101/4.
	msg := Pour(cross(cur), func(total, guests int) int { return total / guests })
	uassert.False(t, HasPassed(bob, 3))
	uassert.True(t, strings.Contains(msg, "split(101, 4) = 25"), msg)
	uassert.True(t, strings.Contains(Render("u/"+bob.String()), "Grader feedback"))
}

func TestMemorisedAnswersFail(cur realm, t *testing.T) {
	carol := testutils.TestAddress("carol")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/" + carol.String() + "/measure/v0"))
	// Hardcodes the fixed cases only.
	table := map[[2]int]int{{100, 4}: 25, {101, 4}: 26, {0, 3}: 0, {7, 7}: 1, {1, 3}: 1, {99999, 1}: 99999}
	Pour(cross(cur), func(total, guests int) int { return table[[2]int{total, guests}] })
	uassert.False(t, HasPassed(carol, 3))
}

func TestHomeworkMustComeFromARealm(cur realm, t *testing.T) {
	dave := testutils.TestAddress("dave")
	testing.SetRealm(testing.NewUserRealm(dave))
	uassert.AbortsWithMessage(t, cur, "hand homework in from a realm you deployed, not from your wallet", func() {
		OpenStall(cross(cur))
	})
	uassert.AbortsWithMessage(t, cur, "hand homework in from a realm you deployed, not from your wallet", func() {
		Pour(cross(cur), goodSplit)
	})
}

func TestHomeworkMustComeFromYourNamespace(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/stall"))
	uassert.AbortsWithMessage(t, cur, "deploy your homework under gno.land/r/<your address>/..., not gno.land/r/demo/stall", func() {
		OpenStall(cross(cur))
	})
}

func TestGuestbookMustBeSignedFromAWallet(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/" + me + "/bot"))
	uassert.AbortsWithMessage(t, cur, "sign the guestbook from your wallet, not from a realm", func() {
		Enroll(cross(cur), "bot")
	})
}

func TestNicknamesAreValidated(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("eve")))
	uassert.AbortsWithMessage(t, cur, "nickname may only use letters, digits, _ and -", func() {
		Enroll(cross(cur), "<b>x")
	})
	uassert.AbortsWithMessage(t, cur, "nickname must be 2 to 20 characters", func() {
		Enroll(cross(cur), "x")
	})
}

func TestWrongRecipeAndUnenrolledTaste(cur realm, t *testing.T) {
	frank := testutils.TestAddress("frank")
	testing.SetRealm(testing.NewUserRealm(frank))
	uassert.AbortsWithMessage(t, cur, "sign the guestbook first (lesson 1)", func() {
		Taste(cross(cur), "barley-honey-rye")
	})
	Enroll(cross(cur), "frank")
	// Someone else's recipe does not work for frank.
	other := Recipe(Ticket(testutils.TestAddress("alice")))
	if other != Recipe(Ticket(frank)) {
		uassert.AbortsWithMessage(t, cur, "not quite: read recipe.gno again, and use your own ticket", func() {
			Taste(cross(cur), other)
		})
	}
	Taste(cross(cur), "  "+strings.ToUpper(Recipe(Ticket(frank)))+" ")
	uassert.True(t, HasPassed(frank, 4))
}

func TestPassingTwiceDoesNotDoubleCount(cur realm, t *testing.T) {
	gina := testutils.TestAddress("gina")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/" + gina.String() + "/stall/v0"))
	OpenStall(cross(cur))
	h := getLearner(gina).Passed[1]
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/" + gina.String() + "/stall/v1"))
	OpenStall(cross(cur))
	uassert.Equal(t, h, getLearner(gina).Passed[1])
	uassert.Equal(t, "gno.land/r/"+gina.String()+"/stall/v0", getLearner(gina).Stall)
	uassert.Equal(t, 2, getLearner(gina).Attempts)
}

func TestRecipeIsDeterministic(t *testing.T) {
	uassert.Equal(t, Recipe(42), Recipe(42))
	uassert.Equal(t, 3, len(strings.Split(Recipe(9999), "-")))
	uassert.Equal(t, Recipe(7), Recipe(-7))
}

func TestPagesRender(t *testing.T) {
	for _, p := range []string{"", "lesson/1", "lesson/2", "lesson/3", "lesson/4", "lesson/9", "class", "u/nope", "u/" + me, "zzz"} {
		if Render(p) == "" {
			t.Errorf("empty page for %q", p)
		}
	}
	uassert.True(t, strings.Contains(Render("lesson/1"), `<gno-form exec="Enroll">`))
}

func TestFeedAndJSON(cur realm, t *testing.T) {
	hana := testutils.TestAddress("hana")
	testing.SetRealm(testing.NewUserRealm(hana))
	Enroll(cross(cur), "hana")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/" + hana.String() + "/measure/v0"))
	Pour(cross(cur), func(total, guests int) int { return total / guests })
	feed := FeedJSON()
	uassert.True(t, strings.HasPrefix(feed, `[{"height":`), feed)
	uassert.True(t, strings.Contains(feed, `"lesson":3,"passed":false`), feed)
	uassert.True(t, strings.Contains(LearnerJSON(hana.String()), `"nick":"hana"`))
	uassert.True(t, strings.Contains(LearnerJSON(testutils.TestAddress("nobody").String()), `"enrolled":false`))
	uassert.Equal(t, `{"error":"not an address"}`, LearnerJSON("nope"))
	uassert.True(t, strings.HasPrefix(StatsJSON(), `{"learners":`))
	uassert.True(t, strings.HasPrefix(ClassJSON(), `[{"n":`))
}

func TestOnlyAdminSetsWebApp(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("mallory")))
	uassert.AbortsWithMessage(t, cur, "only the admin can set the web app link", func() {
		SetWebApp(cross(cur), "https://evil.example")
	})
}

func TestJSONEscapes(t *testing.T) {
	uassert.Equal(t, `"a\"b\\c\n\u0001"`, jsonStr("a\"b\\c\n\x01"))
}

func TestArtRenders(t *testing.T) {
	for n := 1; n <= lessonCount; n++ {
		uassert.True(t, strings.HasPrefix(lessonArt(n), "![" ))
	}
	for _, r := range []string{"", "Apprentice", "Journeyman", "Master"} {
		uassert.True(t, strings.Contains(medal(r, 2), "data:image/svg+xml;base64,"))
	}
	uassert.True(t, strings.Contains(heroSign(), "data:image/svg+xml;base64,"))
}

func TestPixelFont(t *testing.T) {
	uassert.Equal(t, len(glyphs), len([]rune(glyphChars)))
	for i, g := range glyphs {
		uassert.Equal(t, 35, len(g), ufmt.Sprintf("glyph %d", i))
	}
	uassert.Equal(t, 0, textWidth("", 2))
	uassert.Equal(t, 58, textWidth("Apprentice"[:5], 2))
}

func TestSpriteMergesRuns(t *testing.T) {
	var b strings.Builder
	cv := newCanvas(6, 1, 2)
	cv.sprite([]string{"GGG.RG"}, 0, 0)
	cv.svg(&b, 0, 0)
	uassert.Equal(t, "<path fill='#4a9e3a' d='M0 0h6v2h-6zM10 0h2v2h-2z'/><path fill='#c8423a' d='M8 0h2v2h-2z'/>", b.String())
}

func TestClassArtAndGround(t *testing.T) {
	uassert.True(t, strings.Contains(classSVG(nil), "href='#Visitor'"))
	many := []string{}
	for i := 0; i < 30; i++ {
		many = append(many, ufmt.Sprintf("g1fake%02d", i))
	}
	uassert.Equal(t, 20, strings.Count(classSVG(many), "<use "))
	uassert.True(t, strings.HasPrefix(ground(), "![](data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(Render("class"), "![The class: "))
}

func TestRepeatPassStaysOutOfTheFeed(cur realm, t *testing.T) {
	hal := testutils.TestAddress("hal")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/" + hal.String() + "/stall/v0"))
	OpenStall(cross(cur))
	n := len(feed)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/" + hal.String() + "/stall/v1"))
	msg := OpenStall(cross(cur))
	uassert.Equal(t, n, len(feed))
	uassert.True(t, strings.Contains(msg, "already passed"))
}
