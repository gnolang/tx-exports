package spellcask

import (
	"strconv"
	"strings"

	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/hive/v1"
	"gno.land/r/sys/users"
)

const home = "/r/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/spellcask/v3"

// Render serves "" (today), "player/<addr>", "day/<puzzle number>" and "rules".
func Render(path string) string {
	kind, arg, _ := strings.Cut(path, "/")
	switch {
	case path == "":
		return renderToday()
	case path == "rules":
		return renderRules()
	case kind == "player":
		return renderPlayer(address(arg))
	case kind == "day":
		return renderDay(arg)
	}
	return "# Not found\n\n[Back to today](" + home + ")"
}

func renderToday() string {
	day := today()
	b := viewBoard(day)
	out := ufmt.Sprintf("# Spellcask #%d\n\n*The barkeep has chalked today's letters on a fresh cask.*\n\n%s\n\n", b.Puzzle.Number, hiveSVG(b.Puzzle))
	out += ufmt.Sprintf("**%s** (%s) - max score **%d** - **%s** today\n\n",
		count(b.Puzzle.Words, "word"), count(b.Puzzle.Pangrams, "pangram"), b.Puzzle.MaxScore, count(b.entries.Size(), "player"))
	out += howToPlay(b.Puzzle)
	out += "## [Play today's puzzle](" + home + "$help#func-Play)\n\n"
	out += "Words box, then **Execute**.\n\n"
	return out + "## Top 10\n\n" + boardTable(b, 10)
}

// howToPlay is the on-page tutorial. It must stay short enough for a phone screen.
func howToPlay(p hive.Puzzle) string {
	return "## How to play\n\n" +
		"1. Find words of 4+ letters that use the center letter **" + strings.ToUpper(string(p.Center)) + "** and only the hive letters. Letters can repeat.\n" +
		"2. Click **Play today's puzzle** below, type one or more words in the **words** box, separated by spaces, and press **Execute**.\n" +
		"3. Approve in Adena, then reload this page to see your score.\n\n" +
		"Scoring: 4 letters = 1 point, longer = 1 per letter. A pangram uses all seven letters (+7). See the [ranks](" + home + ":rules).\n\n" +
		"**New here?** Install the [Adena](https://adena.app) extension in Chrome, switch it to the Onyx testnet and get free test GNOT at the [faucet](https://faucet.gno.land). Playing needs a computer; phones can follow along.\n\n"
}

func renderRules() string {
	out := "# Spellcask rules\n\nThe steps to play are under **How to play** on [today's page](" + home + "). There is no letter S.\n\n" +
		"- 4 letters: 1 point. Longer words: 1 point per letter.\n" +
		"- A pangram uses all seven letters and earns 7 extra points.\n" +
		"- A word counts once per player per day.\n" +
		"- One puzzle a day (UTC). Play on consecutive days to build a streak.\n\n## Ranks\n\n"
	for _, r := range hive.Ranks() {
		out += ufmt.Sprintf("- %s: %d%% of the max score\n", r.Name, r.MinPercent)
	}
	return out + "\n[Back to today](" + home + ")"
}

func renderPlayer(who address) string {
	if !who.IsValid() {
		return "# Unknown player\n\nThat is not a valid address."
	}
	day := today()
	b := viewBoard(day)
	e, p := b.entryOf(who), playerOf(who)
	if e == nil {
		return "# " + nameOf(who) + "\n\nNo words found today yet. [Play](" + home + ")"
	}
	rank := hive.RankOf(e.Score, b.Puzzle.MaxScore)
	out := ufmt.Sprintf("# %s the %s\n\n**%s** - streak %d (best %d)\n\n",
		nameOf(who), rank.Name, count(e.Score, "point"), p.streakOn(day), p.BestStreak)
	out += "Words today: " + strings.Join(e.Words, ", ") + "\n\n"
	return out + "Share: `" + shareLine(b, e, p.streakOn(day)) + "`"
}

func renderDay(arg string) string {
	n, err := strconv.Atoi(arg)
	if err != nil || n < 1 {
		return "# Not found\n\nUse day/<puzzle number>."
	}
	b := boardOf(n - 1)
	if b == nil {
		return ufmt.Sprintf("# Spellcask #%d\n\nNobody played this day.", n)
	}
	out := ufmt.Sprintf("# Spellcask #%d\n\n%s - max score %d\n\n## Board\n\n", n, count(b.entries.Size(), "player"), b.Puzzle.MaxScore)
	out += boardTable(b, 10) + "\n## Pangram finders\n\n"
	shown, more := 0, 0
	b.entries.Iterate("", "", func(addr string, v any) bool {
		if e := v.(*entry); e.Pangrams > 0 {
			if shown == maxFinders {
				more++
				return false
			}
			out += ufmt.Sprintf("- %s (%d)\n", nameOf(address(addr)), e.Pangrams)
			shown++
		}
		return false
	})
	if shown == 0 {
		out += "Nobody found one.\n"
	}
	if more > 0 {
		out += ufmt.Sprintf("\nand %d more.\n", more)
	}
	return out
}

// shareLine shows progress without revealing words.
func shareLine(b *dayBoard, e *entry, streak int) string {
	return ufmt.Sprintf("Spellcask #%d · %s · %d pts · %d pangram%s · streak %d",
		b.Puzzle.Number, hive.RankOf(e.Score, b.Puzzle.MaxScore).Name, e.Score, e.Pangrams, plural(e.Pangrams), streak)
}

// maxFinders caps the pangram list so a busy day stays cheap to render.
const maxFinders = 20

// count writes n with its noun, "1 player", "2 players".
func count(n int, noun string) string {
	return strconv.Itoa(n) + " " + noun + plural(n)
}

func plural(n int) string {
	if n == 1 {
		return ""
	}
	return "s"
}

// boardTable has three columns so it fits a phone. A diamond marks pangrams.
func boardTable(b *dayBoard, n int) string {
	if b.entries.Size() == 0 {
		return "Nobody has scored yet. Be the first.\n"
	}
	out := "| # | Player | Score |\n|---|---|---|\n"
	legend := false
	b.top(n, func(place int, who address, e *entry) {
		mark := ""
		if e.Pangrams > 0 {
			mark, legend = " ◆", true
			if e.Pangrams > 1 {
				mark += strconv.Itoa(e.Pangrams)
			}
		}
		out += ufmt.Sprintf("| %d | [%s](%s:player/%s) | %d · %s%s |\n", place, nameOf(who), home, who,
			e.Score, hive.RankOf(e.Score, b.Puzzle.MaxScore).Name, mark)
	})
	if legend {
		out += "\n◆ found a pangram\n"
	}
	return out
}

// nameOf is the player's registered gno.land username, else the short address.
// Callers resolve only the rows they show.
func nameOf(a address) string {
	if u := users.ResolveAddress(a); u != nil {
		return u.Name()
	}
	return shortAddr(a)
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 13 {
		return s
	}
	return s[:6] + "..." + s[len(s)-4:]
}

// hiveSVG draws the seven letters as hexagons, center letter highlighted.
func hiveSVG(p hive.Puzzle) string {
	cell := [7][2]int{{0, 0}, {72, 0}, {36, 62}, {-36, 62}, {-72, 0}, {-36, -62}, {36, -62}}
	c := svg.NewCanvas(300, 280).WithViewBox(0, 0, 300, 280)
	for i, l := range strings.ToUpper(p.Letters()) {
		x, y := 150+cell[i][0], 140+cell[i][1]
		fill := "#f3e3c0"
		if i == 0 {
			fill = "#e8a33d"
		}
		c.Append(svg.NewPolygon(hexPoints(x, y), fill))
		t := svg.NewText(x, y+10, string(l), "#3b2a1a")
		t.Attr.Style = "text-anchor:middle;font:bold 28px sans-serif"
		c.Append(t)
	}
	return c.Render("Hive: center letter " + strings.ToUpper(string(p.Center)) + ", outer letters " + strings.ToUpper(p.Outer))
}

func hexPoints(x, y int) string {
	pts := [6][2]int{{0, -40}, {35, -20}, {35, 20}, {0, 40}, {-35, 20}, {-35, -20}}
	s := ""
	for _, d := range pts {
		s += ufmt.Sprintf("%d,%d ", x+d[0], y+d[1])
	}
	return strings.TrimSpace(s)
}
