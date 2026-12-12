package hunchbook

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	asker = testutils.TestAddress("asker")
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

const minute = 12 // heights per minute at 5s blocks

func reset() {
	questions = avl.NewTree()
	profiles = avl.NewTree()
	board = avl.NewTree()
	lastID = 0
}

func TestFullRound(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(asker))
	id := Ask(cross(cur), "Will block 2,000,000 be produced before Friday?", 60, 0)
	uassert.Equal(t, 1, id)

	testing.SetRealm(testing.NewUserRealm(alice))
	Forecast(cross(cur), id, 60)
	Forecast(cross(cur), id, 80) // changed; only this one counts
	testing.SetRealm(testing.NewUserRealm(bob))
	Forecast(cross(cur), id, 30)

	st, ans, n, crowd := QuestionInfo(id)
	uassert.Equal(t, StatusOpen, st)
	uassert.Equal(t, "", ans)
	uassert.Equal(t, 2, n)
	uassert.Equal(t, 55, crowd)
	pct, score := ForecastOf(id, alice)
	uassert.Equal(t, 80, pct)
	uassert.Equal(t, -1, score)

	testing.SkipHeights(61 * minute)
	testing.SetRealm(testing.NewUserRealm(asker))
	Resolve(cross(cur), id, "Yes", "https://onyx.testnets.gno.land/status")

	st, ans, _, _ = QuestionInfo(id)
	uassert.Equal(t, StatusResolved, st)
	uassert.Equal(t, "yes", ans)
	_, score = ForecastOf(id, alice)
	uassert.Equal(t, 400, score) // (100-80)^2
	_, score = ForecastOf(id, bob)
	uassert.Equal(t, 4900, score) // (100-30)^2

	nA, meanA, skillA := RecordOf(alice)
	uassert.Equal(t, 1, nA)
	uassert.Equal(t, 400, meanA)
	uassert.Equal(t, 84, skillA)
	nB, meanB, skillB := RecordOf(bob)
	uassert.Equal(t, 1, nB)
	uassert.Equal(t, 4900, meanB)
	uassert.Equal(t, -96, skillB)
	nX, meanX, _ := RecordOf(asker)
	uassert.Equal(t, 0, nX)
	uassert.Equal(t, -1, meanX)

	// nothing more can happen to a resolved question
	uassert.AbortsContains(t, cur, "already resolved", func() { Resolve(cross(cur), id, "no", "oops") })
	uassert.AbortsContains(t, cur, "already resolved", func() { Void(cross(cur), id, "oops") })
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "question is resolved", func() { Forecast(cross(cur), id, 50) })
}

func TestAskValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(asker))
	uassert.AbortsContains(t, cur, "question must be 8 to 140 characters", func() { Ask(cross(cur), "short?", 60, 0) })
	uassert.AbortsContains(t, cur, "question must be 8 to 140 characters", func() { Ask(cross(cur), strings.Repeat("x", 141), 60, 0) })
	uassert.AbortsContains(t, cur, "closeMins must be between", func() { Ask(cross(cur), "Valid question here?", 0, 0) })
	uassert.AbortsContains(t, cur, "closeMins must be between", func() { Ask(cross(cur), "Valid question here?", 60*24*366, 0) })
	// whitespace and newlines collapse to one line
	id := Ask(cross(cur), "  Will   it\n\nrain   tomorrow?  ", 10, 0)
	q := mustGet(id)
	uassert.Equal(t, "Will it rain tomorrow?", q.Title)
	// a 140-character question in multibyte text is accepted
	Ask(cross(cur), strings.Repeat("é", 140), 10, 0)
}

func TestForecastRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(asker))
	id := Ask(cross(cur), "Will the demo finish on time?", 30, 0)
	uassert.AbortsContains(t, cur, "cannot forecast", func() { Forecast(cross(cur), id, 50) })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "between 1 and 99", func() { Forecast(cross(cur), id, 0) })
	uassert.AbortsContains(t, cur, "between 1 and 99", func() { Forecast(cross(cur), id, 100) })
	uassert.AbortsContains(t, cur, "there is no question 9", func() { Forecast(cross(cur), 9, 50) })
	Forecast(cross(cur), id, 1)
	Forecast(cross(cur), id, 99)
	f := mustGet(id).byAddr.Get(alice.String()).(*Entry)
	uassert.Equal(t, 2, f.Changes)
	uassert.Equal(t, 99, f.Pct)

	testing.SkipHeights(30 * minute) // exactly at the close
	uassert.AbortsContains(t, cur, "question has closed", func() { Forecast(cross(cur), id, 50) })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "question has closed", func() { Forecast(cross(cur), id, 50) })
}

func TestResolveRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(asker))
	id := Ask(cross(cur), "Will the tests pass first time?", 10, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	Forecast(cross(cur), id, 70)

	testing.SetRealm(testing.NewUserRealm(asker))
	uassert.AbortsContains(t, cur, "has not closed yet", func() { Resolve(cross(cur), id, "yes", "src") })
	testing.SkipHeights(11 * minute)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "only the asker", func() { Resolve(cross(cur), id, "yes", "src") })
	testing.SetRealm(testing.NewUserRealm(asker))
	uassert.AbortsContains(t, cur, "answer must be yes or no", func() { Resolve(cross(cur), id, "maybe", "src") })
	uassert.AbortsContains(t, cur, "give a source or reason", func() { Resolve(cross(cur), id, "no", "   ") })
	Resolve(cross(cur), id, " NO ", strings.Repeat("s", 500))
	q := mustGet(id)
	uassert.False(t, q.Yes)
	uassert.Equal(t, 200, len(q.Source))
	_, score := ForecastOf(id, alice)
	uassert.Equal(t, 4900, score)
}

func TestVoid(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(asker))
	a := Ask(cross(cur), "Ambiguous question, to be voided?", 60, 0)
	b := Ask(cross(cur), "Question the asker forgets about?", 60, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	Forecast(cross(cur), a, 90)
	Forecast(cross(cur), b, 90)

	// the asker can void an open question at any time
	testing.SetRealm(testing.NewUserRealm(asker))
	Void(cross(cur), a, "Wording was ambiguous")
	st, _, _, _ := QuestionInfo(a)
	uassert.Equal(t, StatusVoided, st)
	n, _, _ := RecordOf(alice)
	uassert.Equal(t, 0, n) // nothing scored

	// others must wait 30 days after the close
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "until 30 days after it closes", func() { Void(cross(cur), b, "stale") })
	testing.SkipHeights(60*minute + 30*24*60*minute - 1)
	uassert.AbortsContains(t, cur, "until 30 days after it closes", func() { Void(cross(cur), b, "stale") })
	testing.SkipHeights(1)
	Void(cross(cur), b, "stale")
	q := mustGet(b)
	uassert.Equal(t, StatusVoided, q.Status)
	uassert.True(t, strings.HasPrefix(q.Source, "Not resolved within 30 days"))
	testing.SetRealm(testing.NewUserRealm(asker))
	uassert.AbortsContains(t, cur, "already voided", func() { Resolve(cross(cur), b, "yes", "late") })
}

func TestRecordAcrossQuestions(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(asker))
	ids := []int{
		Ask(cross(cur), "First question of the round?", 5, 0),
		Ask(cross(cur), "Second question of the round?", 5, 0),
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	ids = append(ids, Ask(cross(cur), "Third question of the round?", 5, 0))
	testing.SetRealm(testing.NewUserRealm(alice))
	Forecast(cross(cur), ids[0], 70) // yes -> 900
	Forecast(cross(cur), ids[1], 80) // yes -> 400
	Forecast(cross(cur), ids[2], 70) // no  -> 4900
	testing.SetRealm(testing.NewUserRealm(bob))
	for _, id := range ids {
		Forecast(cross(cur), id, 50) // always 2500
	}
	testing.SkipHeights(6 * minute)
	testing.SetRealm(testing.NewUserRealm(asker))
	Resolve(cross(cur), ids[0], "yes", "src")
	Resolve(cross(cur), ids[1], "yes", "src")
	uassert.Equal(t, 0, len(leaderboard())) // only 2 scored forecasts each so far
	testing.SetRealm(testing.NewUserRealm(carol))
	Resolve(cross(cur), ids[2], "no", "src")

	n, mean, skill := RecordOf(alice)
	uassert.Equal(t, 3, n)
	uassert.Equal(t, 2067, mean)
	uassert.Equal(t, 17, skill)
	n, mean, skill = RecordOf(bob)
	uassert.Equal(t, 3, n)
	uassert.Equal(t, 2500, mean)
	uassert.Equal(t, 0, skill)

	board := leaderboard()
	uassert.Equal(t, 2, len(board))
	uassert.Equal(t, alice, board[0].Addr)
	uassert.Equal(t, bob, board[1].Addr)

	page := Render("u/" + alice.String())
	uassert.True(t, strings.Contains(page, "| 70 to 79% | 2 | 70% | 50% |"), "calibration row for 70s")
	uassert.True(t, strings.Contains(page, "| 80 to 89% | 1 | 80% | 100% |"), "calibration row for 80s")
}

func TestForecasterCap(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(asker))
	id := Ask(cross(cur), "How many forecasters fit on one question?", 60, 0)
	for i := 0; i < maxForecasters; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("f" + itoa(i))))
		Forecast(cross(cur), id, 50)
	}
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("late")))
	uassert.AbortsContains(t, cur, "already has 100 forecasters", func() { Forecast(cross(cur), id, 50) })
	// an existing forecaster can still change their forecast
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("f0")))
	Forecast(cross(cur), id, 60)
	testing.SkipHeights(61 * minute)
	testing.SetRealm(testing.NewUserRealm(asker))
	Resolve(cross(cur), id, "yes", "src")
	_, _, n, _ := QuestionInfo(id)
	uassert.Equal(t, maxForecasters, n)
	// Resolve scored the first batch; Settle scores the rest, 8 at a time
	st, _, _, _ := QuestionInfo(id)
	uassert.Equal(t, StatusScoring, st)
	uassert.Equal(t, settleBatch, ScoredCount(id))
	for ScoredCount(id) < maxForecasters {
		Settle(cross(cur), id, settleBatch)
	}
	st, _, _, _ = QuestionInfo(id)
	uassert.Equal(t, StatusResolved, st)
	_, score := ForecastOf(id, testutils.TestAddress("f0"))
	uassert.Equal(t, 1600, score) // forecast 60, yes
	_, score = ForecastOf(id, testutils.TestAddress("f99"))
	uassert.Equal(t, 2500, score)
}

func TestRenderEscapesUserText(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(asker))
	id := Ask(cross(cur), "Will [this](https://evil.example) | break <b>pages</b>?", 5, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	Forecast(cross(cur), id, 40)
	for _, page := range []string{Render(""), Render("q/1"), Render("u/" + alice.String())} {
		uassert.False(t, strings.Contains(page, "[this](https://evil.example)"), "link must be escaped")
		uassert.False(t, strings.Contains(page, "<b>"), "html must be escaped")
		uassert.True(t, strings.Contains(page, "\\[this\\]"), "escaped title present")
	}
}

func TestRenderPages(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No open questions right now."))
	uassert.True(t, strings.Contains(Render("q/1"), "There is no question 1."))
	uassert.True(t, strings.Contains(Render("q/x"), "Question ids are numbers."))
	uassert.True(t, strings.Contains(Render("u/nope"), "not a valid address"))
	uassert.True(t, strings.Contains(Render("u/"+alice.String()), "No questions or forecasts yet."))
	uassert.Equal(t, "# Not found", Render("elsewhere"))

	testing.SetRealm(testing.NewUserRealm(asker))
	id := Ask(cross(cur), "Will the page show this question?", 5, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	Forecast(cross(cur), id, 65)
	home := Render("")
	uassert.True(t, strings.Contains(home, "## Open for forecasts"))
	uassert.True(t, strings.Contains(home, "| 65% |"))
	testing.SkipHeights(6 * minute)
	uassert.True(t, strings.Contains(Render(""), "Closed, waiting for the asker"))
	uassert.True(t, strings.Contains(Render("q/1"), "waiting for the asker to resolve it"))
	testing.SetRealm(testing.NewUserRealm(asker))
	Resolve(cross(cur), id, "no", "Checked the page myself")
	q1 := Render("q/1")
	uassert.True(t, strings.Contains(q1, "**Resolved NO**"))
	uassert.True(t, strings.Contains(q1, "| 4225 |")) // 65^2
	uassert.True(t, strings.Contains(Render(""), "**NO**"))
}

func itoa(i int) string {
	if i == 0 {
		return "0"
	}
	s := ""
	for i > 0 {
		s = string(rune('0'+i%10)) + s
		i /= 10
	}
	return s
}
