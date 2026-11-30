package spellcask

import (
	"encoding/base64"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nt/uassert/v0"

	"gno.land/p/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/hive/v1"
	"gno.land/r/sys/users"
)

func contains(t *testing.T, out string, wants ...string) {
	t.Helper()
	for _, w := range wants {
		if !strings.Contains(out, w) {
			t.Errorf("output lacks %q:\n%s", w, out)
		}
	}
}

func TestRenderToday(cur realm, t *testing.T) {
	fresh()
	four, five, _ := answers(t)
	p := hive.ForDay(0)
	play(cur, alice, four.word+" "+five.word)
	play(cur, bob, four.word)

	out := Render("")

	contains(t, out,
		"# Spellcask #1",
		"![Hive: center letter "+strings.ToUpper(string(p.Center)),
		"data:image/svg+xml;base64,",
		"**"+itoa(p.Words)+" words** ("+itoa(p.Pangrams)+" pangram"+plural(p.Pangrams)+") - max score **"+itoa(p.MaxScore)+"**",
		"**2 players** today",
		"## How to play",
		"center letter **"+strings.ToUpper(string(p.Center))+"**", "up to 64 words",
		"[ranks](/r/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/spellcask/v4:rules)",
		"**New here?**", "(https://adena.app)", "(https://faucet.gno.land)", "Onyx testnet", "phones can follow along",
		"## [Play today's puzzle](",
		"/spellcask/v4$help#func-Play",
		"Words box, then **Execute**.",
		"## Top 10",
		"| # | Player | Score |",
		"| 1 | ["+shortAddr(alice)+"]",
		"| 2 | ["+shortAddr(bob)+"]",
		"| 6 · ", "| 1 · ", // score then rank
	)
	uassert.False(t, strings.Contains(out, "Pangrams |"), "no pangram column")
	uassert.True(t, strings.Index(out, shortHive(p)) < strings.Index(out, "**2 players** today"), "hive before stats")
	uassert.True(t, strings.Index(out, "**2 players** today") < strings.Index(out, "## How to play"), "stats before tutorial")
	uassert.True(t, strings.Index(out, "## How to play") < strings.Index(out, "## [Play today's puzzle]"), "tutorial before the play link")
	uassert.True(t, strings.Index(out, "## [Play today's puzzle]") < strings.Index(out, "## Top 10"), "play comes before the board")
	uassert.True(t, strings.Index(out, shortAddr(alice)) < strings.Index(out, shortAddr(bob)), "alice leads bob")
}

func shortHive(p hive.Puzzle) string { return "![Hive: center letter" }

func TestRenderTodayEmptyBoard(t *testing.T) {
	fresh()
	contains(t, Render(""), "# Spellcask #1", "**0 players**", "Nobody has scored yet")
	Render("player/" + alice.String())
	uassert.Equal(t, 0, days.Size(), "Render must not store a board")
}

func TestRenderHiveSVGHighlightsCenter(t *testing.T) {
	p := hive.ForDay(0)
	out := hiveSVG(p)
	b64 := strings.TrimSuffix(strings.SplitN(out, "base64,", 2)[1], ")")
	raw, err := base64.StdEncoding.DecodeString(b64)
	if err != nil {
		t.Fatal(err)
	}
	svg := string(raw)

	uassert.Equal(t, 7, strings.Count(svg, "<polygon"))
	uassert.Equal(t, 1, strings.Count(svg, `fill="#c8743a"`), "exactly one copper cell")
	for _, l := range strings.ToUpper(p.Letters()) {
		contains(t, svg, ">"+string(l)+"</text>")
	}
	// the highlighted cell comes first and carries the center letter
	first := svg[strings.Index(svg, "<text"):]
	contains(t, first[:strings.Index(first, "</text>")], strings.ToUpper(string(p.Center)))
}

func TestRenderPlayer(cur realm, t *testing.T) {
	fresh()
	four, five, pan := answers(t)
	play(cur, alice, four.word+" "+pan.word)
	nextDay()
	_, five, _ = answers(t) // day 2 has its own puzzle
	play(cur, alice, five.word)

	out := Render("player/" + alice.String())

	p := hive.ForDay(1)
	rank := hive.RankOf(5, p.MaxScore).Name
	contains(t, out, "# "+nameOf(alice)+" the "+rank,
		"Today, #2: **1 of "+itoa(p.Words)+" words**, **5 points** of "+itoa(p.MaxScore)+".",
		"Streak **2** (best 2) · 2 days played",
		"Share: `Spellcask #2 · "+rank+" · 5 pts · 0 pangrams · streak 2`")
	uassert.False(t, strings.Contains(out, "keep it"), "already played today")

	contains(t, Render("player/"+bob.String()), "No words yet on today's puzzle, #2.")
	contains(t, Render("player/nope"), "not a valid address")
}

// Today's words stay off every page, so nobody can copy the leader.
func TestRenderPlayerHidesTodaysWords(cur realm, t *testing.T) {
	fresh()
	four, five, pan := answers(t)
	play(cur, alice, four.word+" "+five.word+" "+pan.word)

	for _, page := range []string{"player/" + alice.String(), "", "day/1"} {
		out := Render(page)
		for _, w := range []string{four.word, five.word, pan.word} {
			uassert.False(t, strings.Contains(strings.ToLower(out), w), page+" shows "+w)
		}
	}
	contains(t, Render("player/"+alice.String()), "**3 of ", "1 pangram")
}

func TestRenderPlayerSaysPointsToTheNextRank(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)
	play(cur, alice, four.word)

	// Puzzle #1 has a max score of 148; Patron starts at 5%, which is 7.4 points.
	uassert.Equal(t, 148, hive.ForDay(0).MaxScore)
	contains(t, Render("player/"+alice.String()), "**7 points** to Patron.")
	uassert.Equal(t, "Top rank reached.", toNextRank(148, 148))
}

// A streak still alive from yesterday shows before today's first play.
func TestRenderPlayerShowsALiveStreakBeforeTodaysPlay(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)
	play(cur, alice, four.word)
	nextDay()

	out := Render("player/" + alice.String())
	contains(t, out, "No words yet on today's puzzle, #2.", "Streak **1** (best 1) · 1 day played · play today to keep it")

	nextDay()
	contains(t, Render("player/"+alice.String()), "Streak **0** (best 1)")
}

func TestRenderPlayerAcceptsAnUppercaseAddress(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)
	play(cur, alice, four.word)

	contains(t, Render("player/"+strings.ToUpper(alice.String())), "# "+nameOf(alice)+" the ", "**1 of ")
}

func TestEveryPageLeadsBackToTheGame(t *testing.T) {
	fresh()
	links := []string{"[Back to today](" + home + ")", "[Play](" + home + "$help#func-Play)"}
	for _, page := range []string{"player/" + alice.String(), "player/nope", "rules", "nowhere", "day/x", "day/1", "day/9"} {
		contains(t, Render(page), links...)
	}
}

func TestRenderShareLineCountsPangrams(cur realm, t *testing.T) {
	fresh()
	_, _, pan := answers(t)
	play(cur, alice, pan.word)
	e := entryToday(alice)
	line := shareLine(hive.ForDay(0), e, 1)
	uassert.Equal(t, "Spellcask #1 · "+hive.RankOf(e.score, hive.ForDay(0).MaxScore).Name+" · "+itoa(e.score)+" pts · 1 pangram · streak 1", line)
	uassert.False(t, strings.Contains(line, pan.word), "share line hides words")
}

func TestRenderPastDay(cur realm, t *testing.T) {
	fresh()
	four, _, pan := answers(t)
	play(cur, alice, pan.word)
	play(cur, bob, four.word)
	play(cur, carol, pan.word) // finds it too, but second
	nextDay()

	out := Render("day/1")

	p := hive.ForDay(0)
	contains(t, out, "# Spellcask #1", "Letters: **G** E I L N U Y · 31 words · max score 148 · 3 players",
		"## Board", "## Pangrams", "2 players found a pangram.",
		"- First to find **"+strings.ToUpper(pan.word)+"**: "+nameOf(alice)+"\n", "## Answers")
	uassert.False(t, strings.Contains(out, "First to find **"+strings.ToUpper(pan.word)+"**: "+nameOf(carol)), "only the first finder")

	// Every answer is listed once, and the count matches the precomputed total.
	list := out[strings.Index(out, "## Answers\n\n")+len("## Answers\n\n"):]
	list = list[:strings.Index(list, "\n")]
	words := strings.Split(list, ", ")
	uassert.Equal(t, p.Words, len(words))
	bold := 0
	for _, w := range words {
		if strings.HasPrefix(w, "**") {
			bold++
			w = strings.Trim(w, "*")
		}
		if _, _, err := hive.Check(p, w); err != nil {
			t.Errorf("%s is listed but %v", w, err)
		}
	}
	uassert.Equal(t, p.Pangrams, bold, "pangrams in bold")
	contains(t, list, "**"+pan.word+"**", four.word)
}

// Today's day page credits the first pangram finder without the word, and
// lists no answers until the day is over.
func TestRenderTodayDayPageKeepsAnswersHidden(cur realm, t *testing.T) {
	fresh()
	_, _, pan := answers(t)
	play(cur, alice, pan.word)

	out := Render("day/1")
	contains(t, out, "- First to find a "+itoa(len(pan.word))+"-letter pangram: "+nameOf(alice))
	uassert.False(t, strings.Contains(out, "## Answers"), "no answers while the day is open")
}

func TestRenderDayLinksAndLimits(cur realm, t *testing.T) {
	fresh()
	nextDay() // today is puzzle #2

	one := Render("day/1")
	contains(t, one, "Nobody played this day.", "Nobody found one.", "[#2 →]("+home+":day/2)")
	uassert.False(t, strings.Contains(one, "[← #"), "no puzzle before #1")
	two := Render("day/2")
	contains(t, two, "[← #1]("+home+":day/1)", "Letters: **"+strings.ToUpper(string(hive.ForDay(1).Center))+"**")
	uassert.False(t, strings.Contains(two, "#3 →"), "no link to a puzzle that is not open")
	three := Render("day/3")
	contains(t, three, "This puzzle has not opened yet.", "[← #2]")
	uassert.False(t, strings.Contains(three, "Letters:"), "future letters stay hidden")
	contains(t, Render(""), "[Yesterday's answers]("+home+":day/1)")
	contains(t, Render("day/x"), "Use day/<puzzle number>")
	contains(t, Render("day/0"), "Use day/<puzzle number>")
}

// The day board shows at most 10 rows however many played.
func TestRenderDayShowsTenRows(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)
	for i := 0; i < 12; i++ {
		play(cur, testutils.TestAddress("p"+itoa(i)), four.word)
	}
	nextDay()
	out := Render("day/1")
	contains(t, out, "· 12 players")
	uassert.Equal(t, 10, strings.Count(out, ":player/"))
}

func TestRenderRules(t *testing.T) {
	out := Render("rules")
	contains(t, out, "# Spellcask rules", "**How to play**", "7 extra points", "- Stranger: 0%", "- Cask Master: 100%")
}

func TestRenderUnknownPath(t *testing.T) {
	contains(t, Render("nowhere"), "# Not found")
}

func itoa(n int) string { return ufmt.Sprintf("%d", n) }

func TestRenderLinksStayOnV4(t *testing.T) {
	fresh()
	out := Render("")
	contains(t, out, "/spellcask/v4$help#func-Play", "/spellcask/v4:rules")
	if strings.Contains(out, "func=Play") || strings.Contains(out, "/v1") {
		t.Fatalf("Render must not hold a Play txlink or mention v1:\n%s", out)
	}
}

func TestRenderCountsUseSingular(cur realm, t *testing.T) {
	fresh()
	four, _, pan := answers(t)
	play(cur, alice, four.word)

	out := Render("")
	contains(t, out, "**1 player** today")
	uassert.False(t, strings.Contains(out, "1 players"), "singular player")
	contains(t, Render("player/"+alice.String()), "**1 point** of ")

	nextDay()
	four, _, pan = answers(t)
	play(cur, alice, four.word)
	contains(t, Render("day/1"), "· 1 player\n")
	play(cur, bob, pan.word)
	contains(t, Render("day/2"), "· 2 players\n")
	uassert.Equal(t, "1 word", count(1, "word"))
	uassert.Equal(t, "0 pangrams", count(0, "pangram"))
	uassert.Equal(t, "2 words", count(2, "word"))
}

func TestBoardTableIsThreeColumnsWithPangramMark(cur realm, t *testing.T) {
	fresh()
	four, _, pan := answers(t)
	play(cur, alice, pan.word)
	play(cur, bob, four.word)

	out := boardTable(viewBoard(0), hive.ForDay(0))

	rankA := hive.RankOf(scoreOf(alice), hive.ForDay(0).MaxScore).Name
	contains(t, out, "| # | Player | Score |", "|---|---|---|",
		" | "+itoa(len(pan.word)+7)+" · "+rankA+" ◆ |", "◆ found a pangram")
	for _, line := range strings.Split(strings.TrimSpace(out), "\n") {
		if strings.HasPrefix(line, "|") {
			uassert.Equal(t, 4, strings.Count(line, "|"), "three cells in "+line)
		}
	}
	fresh()
	play(cur, bob, four.word)
	uassert.False(t, strings.Contains(boardTable(viewBoard(0), hive.ForDay(0)), "◆"), "no mark or legend without a pangram")
}

// register seeds a username the way genesis does, through the sys/users init controller.
func register(cur realm, name string, who address) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/sys/users/init"))
	if err := users.RegisterUser(cross(cur), name, who); err != nil {
		panic(err)
	}
}

func TestRenderShowsRegisteredUsernames(cur realm, t *testing.T) {
	fresh()
	four, _, pan := answers(t)
	register(cur, "alicia", alice)
	play(cur, alice, pan.word)
	play(cur, bob, four.word)

	today := Render("")
	contains(t, today, "| 1 | [alicia](", "| 2 | ["+shortAddr(bob)+"](")
	uassert.False(t, strings.Contains(today, shortAddr(alice)), "username replaces the short address")
	contains(t, today, ":player/"+alice.String()+")") // links keep the full address

	contains(t, Render("player/"+alice.String()), "# alicia the ")
	contains(t, Render("player/"+bob.String()), "# "+shortAddr(bob)+" the ")

	nextDay()
	contains(t, Render("day/1"), "| 1 | [alicia](")
	uassert.Equal(t, "alicia", nameOf(alice))
	uassert.Equal(t, shortAddr(carol), nameOf(carol))
}

func TestRenderDayCountsPangramFinders(cur realm, t *testing.T) {
	fresh()
	_, _, pan := answers(t)
	for i := 0; i < 23; i++ {
		play(cur, testutils.TestAddress("p"+itoa(i)), pan.word)
	}
	nextDay()
	contains(t, Render("day/1"), "23 players found a pangram.")
}

func TestRenderTavernVoiceOnPlayerPage(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)
	play(cur, alice, four.word)
	contains(t, Render("player/"+alice.String()), " the Stranger")
}

// The answer list matches the totals gen.py computed offline for the schedule.
func TestAnswerListMatchesThePrecomputedTotals(t *testing.T) {
	for _, day := range []int{0, 1, 90, 180, 364} {
		p := hive.ForDay(day)
		list := answerList(p)
		uassert.Equal(t, p.Words, strings.Count(list, ", ")+1, "words on day "+itoa(day))
		uassert.Equal(t, p.Pangrams*2, strings.Count(list, "**"), "pangrams on day "+itoa(day))
	}
}

// The barkeep's line follows the board, and today's board credits the first
// pangram finder without naming the pangram.
func TestRenderBarkeepFollowsTheBoard(cur realm, t *testing.T) {
	fresh()
	four, _, pan := answers(t)
	contains(t, Render(""), "*The barkeep has chalked today's letters on a fresh cask.*")

	play(cur, alice, four.word)
	play(cur, bob, four.word)
	contains(t, Render(""), "*2 patrons at the bar and no pangram yet. The barkeep is smirking.*")

	play(cur, carol, pan.word)
	play(cur, alice, pan.word)
	out := Render("")
	contains(t, out, "*"+nameOf(carol)+" found a pangram first. Drinks on them!*",
		"2 players found a pangram.", "- First to find a "+itoa(len(pan.word))+"-letter pangram: "+nameOf(carol))
	uassert.False(t, strings.Contains(strings.ToLower(out), pan.word), "the pangram stays hidden today")
}
