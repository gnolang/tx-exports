package spellcask

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"

	"gno.land/p/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/hive/v1"
	"gno.land/p/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/wordlist/v1"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

const blocksPerDay = 86400 / 5 // testing.SkipHeights moves time 5s per block

// fresh empties the realm and makes now launch day.
func fresh() {
	days, players = avl.Tree{}, avl.Tree{}
	launchDay = unixDay()
}

func nextDay() { testing.SkipHeights(blocksPerDay) }

func play(cur realm, who address, words string) string {
	testing.SetRealm(testing.NewUserRealm(who))
	return Play(cross(cur), words)
}

// answer is a word that is valid today, and what it must score.
type answer struct {
	word   string
	points int
}

// answers picks, from the real word list, today's first 4-letter word, first
// 5-letter word, and first pangram, with the points the rules give each.
func answers(t *testing.T) (four, five, pangram answer) {
	p := hive.ForDay(today())
	wordlist.Each(func(w string) bool {
		if _, _, err := hive.Check(p, w); err != nil {
			return false
		}
		pan := strings.Trim(p.Letters(), w) == ""
		switch {
		case pan && pangram.word == "":
			pangram = answer{w, len(w) + 7}
		case len(w) == 4 && four.word == "":
			four = answer{w, 1}
		case len(w) == 5 && five.word == "":
			five = answer{w, 5}
		}
		return false
	})
	if four.word == "" || five.word == "" || pangram.word == "" {
		t.Fatalf("puzzle %s lacks a test word: %v %v %v", p.Letters(), four, five, pangram)
	}
	return
}

func TestPlayScoresValidWordsAndListsTheRest(cur realm, t *testing.T) {
	fresh()
	four, five, _ := answers(t)

	msg := play(cur, alice, strings.ToUpper(four.word)+", "+five.word+" qqqq "+four.word)

	uassert.Equal(t, 6, todayBoard().entryOf(alice).Score)
	for _, want := range []string{"+6 points for 2 words.", "qqqq uses a letter", four.word + " was already found"} {
		uassert.True(t, strings.Contains(msg, want), "message "+msg+" lacks "+want)
	}
	uassert.Equal(t, 2, len(todayBoard().entryOf(alice).Words))
}

func TestPlayPangramBonus(cur realm, t *testing.T) {
	fresh()
	_, _, pan := answers(t)

	play(cur, alice, pan.word)

	e := todayBoard().entryOf(alice)
	uassert.Equal(t, pan.points, e.Score)
	uassert.Equal(t, 1, e.Pangrams)
}

func TestPlayRejectsRepeatsAcrossCalls(cur realm, t *testing.T) {
	fresh()
	four, five, _ := answers(t)
	play(cur, alice, four.word)

	msg := play(cur, alice, four.word+" "+five.word)
	uassert.Equal(t, 6, todayBoard().entryOf(alice).Score)
	uassert.True(t, strings.Contains(msg, "+5 points for 1 word."), msg)

	uassert.AbortsContains(t, cur, "already found", func() { play(cur, alice, four.word) })
	uassert.Equal(t, 6, todayBoard().entryOf(alice).Score)
}

func TestPlayPanicsWhenNothingScores(cur realm, t *testing.T) {
	fresh()
	for _, in := range []string{"", " , ", "abc", "qqqq"} {
		uassert.AbortsContains(t, cur, "nothing scored", func() { play(cur, alice, in) })
	}
	uassert.Equal(t, 0, players.Size())
	uassert.Equal(t, 0, todayBoard().entries.Size())
}

func TestPlayersAreScoredSeparately(cur realm, t *testing.T) {
	fresh()
	four, five, _ := answers(t)
	play(cur, alice, four.word)
	play(cur, bob, four.word+" "+five.word)

	uassert.Equal(t, 1, todayBoard().entryOf(alice).Score)
	uassert.Equal(t, 6, todayBoard().entryOf(bob).Score)
}

func TestStreak(cur realm, t *testing.T) {
	fresh()
	streak := func() (int, int) {
		p := playerOf(alice)
		return p.streakOn(today()), p.BestStreak
	}
	check := func(wantStreak, wantBest int) {
		got, best := streak()
		uassert.Equal(t, wantStreak, got)
		uassert.Equal(t, wantBest, best)
	}
	playToday := func() string {
		four, five, _ := answers(t)
		return play(cur, alice, four.word+" "+five.word)
	}

	playToday()
	check(1, 1)
	_, _, pan := answers(t)
	play(cur, alice, pan.word) // same day again: no extra streak
	check(1, 1)

	nextDay()
	playToday()
	check(2, 2)
	nextDay()
	playToday()
	check(3, 3)

	nextDay()
	nextDay() // a day is missed
	uassert.Equal(t, 0, playerOf(alice).streakOn(today()), "lapsed streak shows as 0")
	playToday()
	check(1, 3)
	uassert.Equal(t, 4, playerOf(alice).DaysPlayed)
}

func TestLeaderboardOrder(cur realm, t *testing.T) {
	fresh()
	four, five, pan := answers(t)
	play(cur, alice, four.word)             // 1
	play(cur, bob, five.word)               // 5
	play(cur, carol, four.word)             // 1, after alice
	play(cur, carol, five.word)             // 6, takes the lead
	play(cur, alice, five.word+" "+four.word) // 5 + 1 + 0 -> 6, ties carol but later

	var order []address
	var scores []int
	todayBoard().top(10, func(_ int, who address, e *entry) {
		order = append(order, who)
		scores = append(scores, e.Score)
	})
	uassert.Equal(t, 3, len(order))
	uassert.True(t, order[0] == carol && order[1] == alice && order[2] == bob, "order carol, alice, bob")
	uassert.Equal(t, 6, scores[0])
	uassert.Equal(t, 6, scores[1])
	uassert.Equal(t, 5, scores[2])

	play(cur, bob, pan.word)
	var first address
	todayBoard().top(1, func(_ int, who address, _ *entry) { first = who })
	uassert.True(t, first == bob, "a pangram takes the lead")
}

func todayBoard() *dayBoard {
	b := boardOf(today())
	if b == nil {
		b = boardFor(today())
	}
	return b
}

func TestPlayMessageSingular(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)
	msg := play(cur, alice, four.word)
	uassert.True(t, strings.HasPrefix(msg, "+1 point for 1 word. Today: 1/"), msg)
}
