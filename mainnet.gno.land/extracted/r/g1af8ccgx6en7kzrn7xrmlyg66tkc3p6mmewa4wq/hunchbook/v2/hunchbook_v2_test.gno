package hunchbook

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestSettlePagination(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(asker))
	id := Ask(cross(cur), "Does scoring work in batches?", 5, 0)
	for i := 0; i < 20; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("g" + itoa(i))))
		Forecast(cross(cur), id, 10+i)
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "question is open, nothing to score", func() { Settle(cross(cur), id, 5) })
	testing.SkipHeights(6 * minute)
	testing.SetRealm(testing.NewUserRealm(asker))
	Resolve(cross(cur), id, "no", "src")

	st, ans, _, _ := QuestionInfo(id)
	uassert.Equal(t, StatusScoring, st)
	uassert.Equal(t, "no", ans)
	uassert.Equal(t, 4, ScoredCount(id))
	// the answer cannot change, and nobody can forecast or void while scoring
	uassert.AbortsContains(t, cur, "already scoring", func() { Resolve(cross(cur), id, "yes", "src") })
	uassert.AbortsContains(t, cur, "already scoring", func() { Void(cross(cur), id, "x") })
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "question is scoring", func() { Forecast(cross(cur), id, 50) })
	uassert.AbortsContains(t, cur, "n must be at least 1", func() { Settle(cross(cur), id, 0) })

	uassert.True(t, strings.Contains(Render("q/1"), "scoring in progress: 4 of 20 forecasts scored"))
	uassert.True(t, strings.Contains(Render(""), "scoring, 4 of 20 done"))
	_, s0 := ForecastOf(id, testutils.TestAddress("g0"))
	_, s19 := ForecastOf(id, testutils.TestAddress("g19"))
	uassert.Equal(t, 100, s0) // 10%, answer no
	uassert.Equal(t, -1, s19) // not scored yet

	// anyone can settle; n above the batch size is cut to the batch size
	Settle(cross(cur), id, 100)
	uassert.Equal(t, 8, ScoredCount(id))
	Settle(cross(cur), id, 2)
	uassert.Equal(t, 10, ScoredCount(id))
	for i := 0; i < 2; i++ {
		Settle(cross(cur), id, 4)
	}
	uassert.Equal(t, 18, ScoredCount(id))
	st, _, _, _ = QuestionInfo(id)
	uassert.Equal(t, StatusScoring, st)
	Settle(cross(cur), id, 4) // only two left
	uassert.Equal(t, 20, ScoredCount(id))
	st, _, _, _ = QuestionInfo(id)
	uassert.Equal(t, StatusResolved, st)
	_, s19 = ForecastOf(id, testutils.TestAddress("g19"))
	uassert.Equal(t, 29*29, s19)
	uassert.AbortsContains(t, cur, "question is resolved, nothing to score", func() { Settle(cross(cur), id, 1) })
	n, _, _ := RecordOf(testutils.TestAddress("g19"))
	uassert.Equal(t, 1, n)
}

func TestAskLimit(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(asker))
	uassert.AbortsContains(t, cur, "limit must be 0", func() { Ask(cross(cur), "Valid question here?", 5, -1) })
	uassert.AbortsContains(t, cur, "limit must be 0", func() { Ask(cross(cur), "Valid question here?", 5, 101) })
	id := Ask(cross(cur), "Small question with two slots?", 5, 2)
	uassert.Equal(t, 2, mustGet(id).Cap)
	testing.SetRealm(testing.NewUserRealm(alice))
	Forecast(cross(cur), id, 50)
	testing.SetRealm(testing.NewUserRealm(bob))
	Forecast(cross(cur), id, 50)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "question already has 2 forecasters", func() { Forecast(cross(cur), id, 50) })
	testing.SetRealm(testing.NewUserRealm(alice))
	Forecast(cross(cur), id, 60) // existing forecasters can still change
	testing.SetRealm(testing.NewUserRealm(asker))
	id2 := Ask(cross(cur), "Default limit question?", 5, 0)
	uassert.Equal(t, maxForecasters, mustGet(id2).Cap)
}

func TestLeaderboardNeedsTwoAskers(cur realm, t *testing.T) {
	reset()
	// One asker, four questions: alice forecasts 99 on every yes answer and
	// still does not rank, because every question has the same asker.
	testing.SetRealm(testing.NewUserRealm(asker))
	var ids []int
	for i := 0; i < 4; i++ {
		ids = append(ids, Ask(cross(cur), "Same asker question number "+itoa(i)+"?", 5, 0))
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, id := range ids {
		Forecast(cross(cur), id, 99)
	}
	testing.SkipHeights(6 * minute)
	testing.SetRealm(testing.NewUserRealm(asker))
	for _, id := range ids {
		Resolve(cross(cur), id, "yes", "src")
	}
	n, mean, _ := RecordOf(alice)
	uassert.Equal(t, 4, n)
	uassert.Equal(t, 1, mean)
	uassert.Equal(t, 0, len(leaderboard()))
	uassert.True(t, strings.Contains(Render(""), "Nobody has enough scored forecasts yet."))

	// one question from a second asker puts alice on the board
	testing.SetRealm(testing.NewUserRealm(bob))
	id := Ask(cross(cur), "A different asker's question?", 5, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	Forecast(cross(cur), id, 99)
	testing.SkipHeights(6 * minute)
	testing.SetRealm(testing.NewUserRealm(bob))
	Resolve(cross(cur), id, "yes", "src")
	b := leaderboard()
	uassert.Equal(t, 1, len(b))
	uassert.Equal(t, alice, b[0].Addr)
}

func TestLeaderboardOrderAndUpdate(cur realm, t *testing.T) {
	reset()
	askers := []address{asker, bob}
	dave := testutils.TestAddress("dave")
	var ids []int
	for i := 0; i < 5; i++ {
		testing.SetRealm(testing.NewUserRealm(askers[i%2]))
		ids = append(ids, Ask(cross(cur), "Round question number "+itoa(i)+"?", 5, 0))
	}
	// alice says 90, carol 50, dave 95 on every question
	for _, id := range ids {
		testing.SetRealm(testing.NewUserRealm(alice))
		Forecast(cross(cur), id, 90)
		testing.SetRealm(testing.NewUserRealm(carol))
		Forecast(cross(cur), id, 50)
		testing.SetRealm(testing.NewUserRealm(dave))
		Forecast(cross(cur), id, 95)
	}
	testing.SkipHeights(6 * minute)
	answers := []string{"yes", "yes", "yes", "no", "no"}
	for i := 0; i < 4; i++ {
		testing.SetRealm(testing.NewUserRealm(askers[i%2]))
		Resolve(cross(cur), ids[i], answers[i], "src")
	}
	// after four: alice (100*3+8100)/4=2100, dave (25*3+9025)/4=2275, carol 2500
	b := leaderboard()
	uassert.Equal(t, 3, len(b))
	uassert.Equal(t, alice, b[0].Addr)
	uassert.Equal(t, dave, b[1].Addr)
	uassert.Equal(t, carol, b[2].Addr)

	// a fifth scored answer, "no", moves the 90s and 95s down: carol is first
	testing.SetRealm(testing.NewUserRealm(askers[4%2]))
	Resolve(cross(cur), ids[4], answers[4], "src")
	b = leaderboard()
	uassert.Equal(t, 3, len(b))
	uassert.Equal(t, carol, b[0].Addr)
	uassert.Equal(t, alice, b[1].Addr)
	uassert.Equal(t, dave, b[2].Addr)
	uassert.Equal(t, 3, len(top)) // nobody is listed twice
	page := Render("")
	uassert.True(t, strings.Contains(page, "| 1 | [") && strings.Contains(page, "| 3 |"))
}

func TestRenderIsBounded(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(asker))
	for i := 0; i < scanLimit+30; i++ {
		Ask(cross(cur), "Bounded page question "+itoa(i)+"?", 5, 0)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 1; i <= userRows+5; i++ {
		Forecast(cross(cur), i, 50)
	}
	home := Render("")
	uassert.Equal(t, listLen, strings.Count(home, "[Bounded page question"))
	user := Render("u/" + alice.String())
	uassert.True(t, strings.Contains(user, "Newest 20 of 25."))
	uassert.Equal(t, userRows, strings.Count(user, "Bounded page question"))
	askerPage := Render("u/" + asker.String())
	uassert.True(t, strings.Contains(askerPage, "Newest 20 of 230."))
}

func onBoard(a address) bool {
	for _, p := range leaderboard() {
		if p.Addr == a {
			return true
		}
	}
	return false
}

func TestLeaderboardTopKEvictionAndReentry(cur realm, t *testing.T) {
	reset()
	askers := []address{asker, bob, asker}
	var fs []address
	for i := 0; i < 12; i++ {
		fs = append(fs, testutils.TestAddress("topk"+itoa(i)))
	}
	var ids []int
	for i := 0; i < 3; i++ {
		testing.SetRealm(testing.NewUserRealm(askers[i]))
		ids = append(ids, Ask(cross(cur), "Top ten question number "+itoa(i)+"?", 5, 0))
	}
	// forecaster i says 10+7i percent; every answer is yes, so a higher number scores better
	for _, id := range ids {
		for i, f := range fs {
			testing.SetRealm(testing.NewUserRealm(f))
			Forecast(cross(cur), id, 10+7*i)
		}
	}
	testing.SkipHeights(6 * minute)
	for i, id := range ids {
		testing.SetRealm(testing.NewUserRealm(askers[i]))
		Resolve(cross(cur), id, "yes", "src")
		for mustGet(id).Status == StatusScoring {
			Settle(cross(cur), id, settleBatch)
		}
	}
	// twelve qualify, the board keeps ten: the two lowest, topk0 and topk1, are out
	b := leaderboard()
	uassert.Equal(t, boardSize, len(b))
	uassert.Equal(t, fs[11], b[0].Addr)
	uassert.Equal(t, fs[2], b[boardSize-1].Addr)
	uassert.False(t, onBoard(fs[0]))
	uassert.False(t, onBoard(fs[1]))
	for i := 1; i < len(b); i++ { // best first
		uassert.True(t, b[i-1].Record.Mean() <= b[i].Record.Mean())
	}
	n, _, _ := RecordOf(fs[0])
	uassert.Equal(t, 3, n) // still has a record, just not on the board

	// topk0 forecasts 99 on three more yes questions and comes back, pushing out the last place
	var more []int
	for i := 0; i < 3; i++ {
		testing.SetRealm(testing.NewUserRealm(askers[i]))
		more = append(more, Ask(cross(cur), "Comeback question number "+itoa(i)+"?", 5, 0))
	}
	for _, id := range more {
		testing.SetRealm(testing.NewUserRealm(fs[0]))
		Forecast(cross(cur), id, 99)
	}
	testing.SkipHeights(6 * minute)
	for i, id := range more {
		testing.SetRealm(testing.NewUserRealm(askers[i]))
		Resolve(cross(cur), id, "yes", "src")
	}
	uassert.True(t, onBoard(fs[0]))
	uassert.False(t, onBoard(fs[2])) // evicted by the comeback
	uassert.True(t, onBoard(fs[3]))
	uassert.Equal(t, boardSize, len(leaderboard()))
	seen := map[string]bool{}
	for _, k := range top {
		uassert.False(t, seen[keyAddr(k)]) // nobody twice
		seen[keyAddr(k)] = true
	}

	// a listed forecaster whose mean gets worse stays listed, in a lower place
	testing.SetRealm(testing.NewUserRealm(asker))
	id := Ask(cross(cur), "Worse mean question number one?", 5, 0)
	testing.SetRealm(testing.NewUserRealm(fs[11]))
	Forecast(cross(cur), id, 1)
	testing.SkipHeights(6 * minute)
	testing.SetRealm(testing.NewUserRealm(asker))
	Resolve(cross(cur), id, "yes", "src")
	uassert.True(t, onBoard(fs[11]))
	uassert.Equal(t, boardSize, len(leaderboard()))
}

func TestLeaderboardMinScoredBoundary(cur realm, t *testing.T) {
	reset()
	askers := []address{asker, bob, asker}
	var ids []int
	for i := 0; i < boardMinN; i++ {
		testing.SetRealm(testing.NewUserRealm(askers[i%len(askers)]))
		ids = append(ids, Ask(cross(cur), "Boundary question number "+itoa(i)+"?", 5, 0))
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, id := range ids {
		Forecast(cross(cur), id, 70)
	}
	testing.SkipHeights(6 * minute)
	// the first two scored forecasts come from two different askers: still not enough
	for i := 0; i < boardMinN-1; i++ {
		testing.SetRealm(testing.NewUserRealm(askers[i%len(askers)]))
		Resolve(cross(cur), ids[i], "yes", "src")
	}
	n, _, _ := RecordOf(alice)
	uassert.Equal(t, boardMinN-1, n)
	uassert.Equal(t, 2, len(profile(alice).Askers))
	uassert.False(t, onBoard(alice))
	uassert.Equal(t, 0, len(top))
	// the third scored forecast puts her on the board
	testing.SetRealm(testing.NewUserRealm(askers[(boardMinN-1)%len(askers)]))
	Resolve(cross(cur), ids[boardMinN-1], "yes", "src")
	n, _, _ = RecordOf(alice)
	uassert.Equal(t, boardMinN, n)
	uassert.True(t, onBoard(alice))
	uassert.Equal(t, 1, len(top))
}

func TestLeaderboardKeyTies(cur realm, t *testing.T) {
	reset()
	askers := []address{asker, bob, asker, bob}
	names := []string{"tie-a", "tie-b", "tie-c", "tie-d"}
	var fs []address
	for _, n := range names {
		fs = append(fs, testutils.TestAddress(n))
	}
	var ids []int
	for i := 0; i < 4; i++ {
		testing.SetRealm(testing.NewUserRealm(askers[i]))
		ids = append(ids, Ask(cross(cur), "Tie question number "+itoa(i)+"?", 5, 0))
	}
	// everyone says 50 on questions 1 to 3, so all four have the same mean and the same count;
	// the last forecaster also answers question 4 and ends with one more scored forecast
	for i := 0; i < 3; i++ {
		for _, f := range fs {
			testing.SetRealm(testing.NewUserRealm(f))
			Forecast(cross(cur), ids[i], 50)
		}
	}
	testing.SetRealm(testing.NewUserRealm(fs[3]))
	Forecast(cross(cur), ids[3], 50)
	testing.SkipHeights(6 * minute)
	for i := 0; i < 3; i++ {
		testing.SetRealm(testing.NewUserRealm(askers[i]))
		Resolve(cross(cur), ids[i], "yes", "src")
	}
	// equal mean and equal count: ordered by address, lowest first, nobody twice
	b := leaderboard()
	uassert.Equal(t, 4, len(b))
	for i := 1; i < len(b); i++ {
		uassert.True(t, b[i-1].Addr.String() < b[i].Addr.String())
		uassert.Equal(t, b[0].Record.Mean(), b[i].Record.Mean())
	}
	// equal mean, but one forecaster has more scored forecasts: that one goes first
	testing.SetRealm(testing.NewUserRealm(askers[3]))
	Resolve(cross(cur), ids[3], "yes", "src")
	b = leaderboard()
	uassert.Equal(t, 4, len(b))
	uassert.Equal(t, fs[3], b[0].Addr)
	uassert.Equal(t, 4, b[0].Record.N)
	for i := 2; i < len(b); i++ {
		uassert.True(t, b[i-1].Addr.String() < b[i].Addr.String())
	}
	uassert.Equal(t, b[0].Record.Mean(), b[1].Record.Mean())
	uassert.Equal(t, 3, b[1].Record.N)
}
