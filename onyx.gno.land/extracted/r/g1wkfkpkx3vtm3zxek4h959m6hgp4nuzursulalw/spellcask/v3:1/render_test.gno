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
		"*The barkeep has chalked today's letters on a fresh cask.*",
		"**"+itoa(p.Words)+" words** ("+itoa(p.Pangrams)+" pangram"+plural(p.Pangrams)+") - max score **"+itoa(p.MaxScore)+"**",
		"**2 players** today",
		"## How to play",
		"1. Find words of 4+ letters that use the center letter **"+strings.ToUpper(string(p.Center))+"** and only the hive letters. Letters can repeat.",
		"2. Click **Play today's puzzle** below, type one or more words in the **words** box, separated by spaces, and press **Execute**.",
		"3. Approve in Adena, then reload this page to see your score.",
		"Scoring: 4 letters = 1 point, longer = 1 per letter. A pangram uses all seven letters (+7).",
		"[ranks](/r/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/spellcask/v3:rules)",
		"**New here?**", "(https://adena.app)", "(https://faucet.gno.land)", "Onyx testnet", "phones can follow along",
		"## [Play today's puzzle](",
		"/spellcask/v3$help#func-Play",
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
	uassert.Equal(t, 1, strings.Count(svg, `fill="#e8a33d"`), "exactly one highlighted cell")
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

	rank := hive.RankOf(5, hive.ForDay(1).MaxScore).Name
	contains(t, out, "# "+shortAddr(alice)+" the "+rank, "**5 points** - streak 2 (best 2)", "Words today: "+five.word,
		"Share: `Spellcask #2 · "+rank+" · 5 pts · 0 pangrams · streak 2`")
	uassert.False(t, strings.Contains(out, four.word), "yesterday's words stay hidden")

	contains(t, Render("player/"+bob.String()), "No words found today yet")
	contains(t, Render("player/nope"), "not a valid address")
}

func TestRenderShareLineCountsPangrams(cur realm, t *testing.T) {
	fresh()
	_, _, pan := answers(t)
	play(cur, alice, pan.word)
	e := todayBoard().entryOf(alice)
	line := shareLine(todayBoard(), e, 1)
	uassert.Equal(t, "Spellcask #1 · "+hive.RankOf(e.Score, hive.ForDay(0).MaxScore).Name+" · "+itoa(e.Score)+" pts · 1 pangram · streak 1", line)
	uassert.False(t, strings.Contains(line, pan.word), "share line hides words")
}

func TestRenderPastDay(cur realm, t *testing.T) {
	fresh()
	four, _, pan := answers(t)
	play(cur, alice, pan.word)
	play(cur, bob, four.word)
	nextDay()

	out := Render("day/1")

	contains(t, out, "# Spellcask #1", "2 players", "## Board", "## Pangram finders",
		"- "+shortAddr(alice)+" (1)")
	uassert.False(t, strings.Contains(out, "- "+shortAddr(bob)), "bob found no pangram")
	contains(t, Render("day/2"), "Nobody played this day")
	contains(t, Render("day/x"), "Use day/<puzzle number>")
	contains(t, Render("day/0"), "Use day/<puzzle number>")
}

func TestRenderPastDayWithoutPangrams(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)
	play(cur, bob, four.word)
	contains(t, Render("day/1"), "Nobody found one")
}

func TestRenderRules(t *testing.T) {
	out := Render("rules")
	contains(t, out, "# Spellcask rules", "**How to play**", "7 extra points", "- Stranger: 0%", "- Cask Master: 100%")
}

func TestRenderUnknownPath(t *testing.T) {
	contains(t, Render("nowhere"), "# Not found")
}

func itoa(n int) string { return ufmt.Sprintf("%d", n) }

func TestRenderLinksStayOnV3(t *testing.T) {
	fresh()
	out := Render("")
	contains(t, out, "/spellcask/v3$help#func-Play", "/spellcask/v3:rules")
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
	contains(t, Render("player/"+alice.String()), "**1 point** - ")

	nextDay()
	four, _, pan = answers(t)
	play(cur, alice, four.word)
	contains(t, Render("day/1"), "1 player - max score")
	play(cur, bob, pan.word)
	contains(t, Render("day/2"), "2 players - max score")
	uassert.Equal(t, "1 word", count(1, "word"))
	uassert.Equal(t, "0 pangrams", count(0, "pangram"))
	uassert.Equal(t, "2 words", count(2, "word"))
}

func TestBoardTableIsThreeColumnsWithPangramMark(cur realm, t *testing.T) {
	fresh()
	four, _, pan := answers(t)
	play(cur, alice, pan.word)
	play(cur, bob, four.word)

	out := boardTable(todayBoard(), 10)

	rankA := hive.RankOf(todayBoard().entryOf(alice).Score, hive.ForDay(0).MaxScore).Name
	contains(t, out, "| # | Player | Score |", "|---|---|---|",
		" | "+itoa(len(pan.word)+7)+" · "+rankA+" ◆ |", "◆ found a pangram")
	for _, line := range strings.Split(strings.TrimSpace(out), "\n") {
		if strings.HasPrefix(line, "|") {
			uassert.Equal(t, 4, strings.Count(line, "|"), "three cells in "+line)
		}
	}
	fresh()
	play(cur, bob, four.word)
	uassert.False(t, strings.Contains(boardTable(todayBoard(), 10), "◆"), "no mark or legend without a pangram")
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
	contains(t, Render("day/1"), "- alicia (1)", "| 1 | [alicia](")
	uassert.Equal(t, "alicia", nameOf(alice))
	uassert.Equal(t, shortAddr(carol), nameOf(carol))
}

func TestRenderPangramFindersAreCapped(cur realm, t *testing.T) {
	fresh()
	_, _, pan := answers(t)
	for i := 0; i < maxFinders+3; i++ {
		play(cur, testutils.TestAddress("p"+itoa(i)), pan.word)
	}
	nextDay()
	out := Render("day/1")
	uassert.Equal(t, maxFinders, strings.Count(out, "\n- "), "list stops at the cap")
	contains(t, out, "and 3 more.")
}

func TestRenderTavernVoiceOnPlayerPage(cur realm, t *testing.T) {
	fresh()
	four, _, _ := answers(t)
	play(cur, alice, four.word)
	contains(t, Render("player/"+alice.String()), " the Stranger")
}
