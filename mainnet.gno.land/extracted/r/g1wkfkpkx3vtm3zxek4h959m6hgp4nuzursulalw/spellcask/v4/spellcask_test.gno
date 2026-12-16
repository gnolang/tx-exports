package spellcask

import (
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/ufmt/v0"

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

// entryToday reads who's entry for today without writing anything.
func entryToday(who address) *entry {
	return entryOf(who, today())
}

func scoreOf(who address) int {
	if e := entryToday(who); e != nil {
		return e.score
	}
	return 0
}

func TestPlayScoresValidWordsAndListsTheRest(cur realm, t *testing.T) {
	fresh()
	four, five, _ := answers(t)

	msg := play(cur, alice, strings.ToUpper(four.word)+", "+five.word+" qqqq")

	uassert.Equal(t, 6, scoreOf(alice))
	p := hive.ForDay(0)
	for _, want := range []string{"+6 points for 2 words.", ufmt.Sprintf("Today: 2 of %d words, 6/%d points", p.Words, p.MaxScore), "qqqq uses a letter"} {
		uassert.True(t, strings.Contains(msg, want), "message "+msg+" lacks "+want)
	}
}

func TestPlaySplitsOnAnyWhitespaceOrPunctuation(cur realm, t *testing.T) {
	fresh()
	four, five, pan := answers(t)

	msg := play(cur, alice, four.word+"\t"+five.word+".\n"+strings.ToUpper(pan.word)+"!;")

	uassert.True(t, strings.HasPrefix(msg, ufmt.Sprintf("+%d points for 3 words.", 1+5+pan.points)), msg)
	uassert.False(t, strings.Contains(msg, "Not scored"), msg)
}

func TestPlayCountsARepeatedWordOnce(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)

	msg := play(cur, alice, four.word+" "+four.word+", "+strings.ToUpper(four.word))

	uassert.True(t, strings.HasPrefix(msg, "+1 point for 1 word."), msg)
	uassert.False(t, strings.Contains(msg, "already found"), msg)
}

func TestPlayRefusesMoreThan64Words(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)
	words := strings.Repeat("qqqq ", 63) + four.word

	uassert.True(t, strings.HasPrefix(play(cur, alice, words), "+1 point for 1 word."), "64 words is a legal move")
	fresh()
	uassert.AbortsContains(t, cur, "too many words: 65 given, a move takes at most 64", func() {
		play(cur, alice, words+" "+four.word)
	})
	uassert.Equal(t, 0, days.Size(), "no board stored")
	uassert.Equal(t, 0, players.Size(), "no player stored")
}

func TestPlayRefusesAMoveOver2048Bytes(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)
	padded := four.word + strings.Repeat(" ", maxBytes-len(four.word))

	uassert.True(t, strings.HasPrefix(play(cur, alice, padded), "+1 point"), "2048 bytes is a legal move")
	uassert.AbortsContains(t, cur, "move too long: 2049 bytes, a move takes at most 2048", func() {
		play(cur, bob, padded+" ")
	})
	uassert.True(t, entryToday(bob) == nil, "nothing stored for bob")
}

func TestPlayNamesAtMostTenRefusedWords(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)
	junk := ""
	for i := 0; i < 15; i++ {
		junk += " qqq" + string(rune('a'+i))
	}

	msg := play(cur, alice, four.word+junk)

	uassert.Equal(t, 10, strings.Count(msg, "uses a letter"), msg)
	uassert.True(t, strings.HasSuffix(msg, "; and 5 more."), msg)
	uassert.AbortsContains(t, cur, "; and 5 more", func() { play(cur, alice, junk) })
}

func TestPlayPangramBonus(cur realm, t *testing.T) {
	fresh()
	_, _, pan := answers(t)

	msg := play(cur, alice, pan.word)

	uassert.Equal(t, pan.points, scoreOf(alice))
	uassert.True(t, strings.HasPrefix(msg, ufmt.Sprintf("+%d points for 1 word.", pan.points)), msg)
	contains(t, Render("player/"+alice.String()), "1 pangram")
}

func TestPlayRejectsRepeatsAcrossCalls(cur realm, t *testing.T) {
	fresh()
	four, five, _ := answers(t)
	play(cur, alice, four.word)

	msg := play(cur, alice, four.word+" "+five.word)
	uassert.Equal(t, 6, scoreOf(alice))
	uassert.True(t, strings.Contains(msg, "+5 points for 1 word."), msg)
	uassert.True(t, strings.Contains(msg, four.word+" was already found"), msg)

	uassert.AbortsContains(t, cur, "already found", func() { play(cur, alice, four.word) })
	uassert.Equal(t, 6, scoreOf(alice))
}

// A refused move must leave nothing behind: no board, no player, no entry.
func TestPlayThatScoresNothingStoresNothing(cur realm, t *testing.T) {
	fresh()
	for _, in := range []string{"", " , ", "abc", "qqqq"} {
		uassert.AbortsContains(t, cur, "nothing scored", func() { play(cur, alice, in) })
	}
	uassert.Equal(t, 0, days.Size(), "no day board")
	uassert.Equal(t, 0, players.Size(), "no player")

	four, _, _ := answers(t)
	play(cur, bob, four.word)
	uassert.AbortsContains(t, cur, "nothing scored", func() { play(cur, alice, "qqqq") })
	uassert.Equal(t, 1, players.Size(), "only bob is a player")
	uassert.True(t, entryToday(alice) == nil, "alice has no entry")
	contains(t, Render(""), "**1 player** today")
}

func TestPlayersAreScoredSeparately(cur realm, t *testing.T) {
	fresh()
	four, five, _ := answers(t)
	play(cur, alice, four.word)
	play(cur, bob, four.word+" "+five.word)

	uassert.Equal(t, 1, scoreOf(alice))
	uassert.Equal(t, 6, scoreOf(bob))
}

func TestStreak(cur realm, t *testing.T) {
	fresh()
	check := func(wantStreak, wantBest int) {
		p := playerOf(alice)
		uassert.Equal(t, wantStreak, p.streakOn(today()))
		uassert.Equal(t, wantBest, p.best)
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
	uassert.Equal(t, 4, playerOf(alice).played)
}

// A player whose first play is on puzzle #2 starts at streak 1, not 2.
func TestStreakOfANewPlayerAfterLaunchDay(cur realm, t *testing.T) {
	fresh()
	nextDay()
	four, _, _ := answers(t)
	play(cur, alice, four.word)
	uassert.Equal(t, 1, playerOf(alice).streakOn(today()))
}

func TestLeaderboardOrder(cur realm, t *testing.T) {
	fresh()
	four, five, pan := answers(t)
	play(cur, alice, four.word)               // 1
	play(cur, bob, five.word)                 // 5
	play(cur, carol, four.word)               // 1, after alice
	play(cur, carol, five.word)               // 6, takes the lead
	play(cur, alice, five.word+" "+four.word) // 5 + 1 + 0 -> 6, ties carol but later

	uassert.Equal(t, "carol 6 1, alice 6 1, bob 5 3", standings())

	play(cur, bob, pan.word)
	uassert.True(t, strings.HasPrefix(standings(), "bob "), "a pangram takes the lead")
}

func TestTiedScoresShareAPlace(cur realm, t *testing.T) {
	fresh()
	four, five, _ := answers(t)
	play(cur, alice, four.word)
	play(cur, bob, five.word)
	play(cur, carol, four.word)

	uassert.Equal(t, "bob 5 1, alice 1 2, carol 1 2", standings())
	out := Render("")
	contains(t, out, "| 1 | ["+nameOf(bob), "| 2 | ["+nameOf(alice), "| 2 | ["+nameOf(carol))
}

// The board keeps the true top 10 as players overtake one another.
func TestBoardKeepsTheTopTen(cur realm, t *testing.T) {
	fresh()
	four, five, pan := answers(t)
	for i := 0; i < 12; i++ {
		play(cur, testutils.TestAddress("p"+itoa(i)), four.word) // 12 players on 1 point
	}
	late := testutils.TestAddress("p11")
	uassert.False(t, strings.Contains(Render(""), shortAddr(late)), "the 12th arrival is off the board")

	play(cur, late, five.word+" "+pan.word)
	out := Render("")
	contains(t, out, "| 1 | ["+shortAddr(late))
	uassert.Equal(t, 10, strings.Count(out, ":player/"), "still ten rows")
	uassert.False(t, strings.Contains(out, shortAddr(testutils.TestAddress("p9"))), "p9 dropped off")
}

// standings lists today's board rows as "name score place".
func standings() string {
	names := map[address]string{alice: "alice", bob: "bob", carol: "carol"}
	var rows []string
	viewBoard(today()).rows(func(place int, r row) {
		rows = append(rows, ufmt.Sprintf("%s %d %d", names[r.who], r.score, place))
	})
	return strings.Join(rows, ", ")
}

func TestPlayMessageSingular(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)
	msg := play(cur, alice, four.word)
	uassert.True(t, strings.HasPrefix(msg, "+1 point for 1 word. Today: 1 of "), msg)
}

func TestPlayRefusesCallsFromAnotherRealm(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/proxy"))

	uassert.AbortsContains(t, cur, "calls from another realm are refused", func() { Play(cross(cur), four.word) })
	uassert.Equal(t, 0, players.Size())
}

func TestPlayCreditsTheSignerOfAMsgRun(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)
	testing.SetRealm(runtime.NewRealm(alice, "gno.land/e/"+alice.String()+"/run"))

	Play(cross(cur), four.word)

	uassert.Equal(t, 1, scoreOf(alice))
}
