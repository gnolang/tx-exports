package spellcask

import (
	"strconv"
	"strings"

	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/hive/v1"
	"gno.land/p/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/wordlist/v1"
	"gno.land/r/sys/users"
)

const (
	home     = "/r/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/spellcask/v4"
	playForm = home + "$help#func-Play"
)

// Render serves "" (today), "player/<addr>", "day/<puzzle number>" and "rules".
func Render(path string) string {
	kind, arg, _ := strings.Cut(path, "/")
	switch {
	case path == "":
		return renderToday()
	case path == "rules":
		return renderRules()
	case kind == "player":
		return renderPlayer(address(strings.ToLower(arg)))
	case kind == "day":
		return renderDay(arg)
	}
	return "# Not found\n\nTry day/<puzzle number> or player/<address>.\n\n" + nav()
}

// nav leads every page but today's back to the game.
func nav() string {
	return "[Back to today](" + home + ") · [Play](" + playForm + ")\n"
}

func renderToday() string {
	day := today()
	p, b := hive.ForDay(day), viewBoard(day)
	out := ufmt.Sprintf("# Spellcask #%d\n\n*%s*\n\n%s\n\n", p.Number, barkeep(b), hiveSVG(p))
	out += ufmt.Sprintf("**%s** (%s) - max score **%d** - **%s** today\n\n",
		count(p.Words, "word"), count(p.Pangrams, "pangram"), p.MaxScore, count(b.players, "player"))
	out += howToPlay(p)
	out += "## [Play today's puzzle](" + playForm + ")\n\n"
	out += "Words box, then **Execute**.\n\n"
	out += "## Top 10\n\n" + boardTable(b, p)
	if b.finders > 0 {
		out += "\n" + finders(b, false)
	}
	if day > 0 {
		out += ufmt.Sprintf("\n[Yesterday's answers](%s:day/%d)\n", home, day)
	}
	return out
}

// barkeep is the line over today's hive. It follows the board.
func barkeep(b *dayBoard) string {
	switch {
	case b.players == 0:
		return "The barkeep has chalked today's letters on a fresh cask."
	case len(b.firsts) == 0:
		return count(b.players, "patron") + " at the bar and no pangram yet. The barkeep is smirking."
	}
	return nameOf(b.firsts[0].who) + " found a pangram first. Drinks on them!"
}

// howToPlay is the on-page tutorial. It must stay short enough for a phone screen.
func howToPlay(p hive.Puzzle) string {
	return "## How to play\n\n" +
		"1. Find words of 4+ letters that use the center letter **" + strings.ToUpper(string(p.Center)) + "** and only the hive letters. Letters can repeat.\n" +
		"2. Click **Play today's puzzle** below, type up to 64 words in the **words** box, separated by spaces, and press **Execute**.\n" +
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
	return out + "\n" + nav()
}

// renderPlayer shows a player's progress without today's words, so the page
// cannot be used to copy answers.
func renderPlayer(who address) string {
	if !who.IsValid() {
		return "# Unknown player\n\nThat is not a valid address.\n\n" + nav()
	}
	day := today()
	puzzle := hive.ForDay(day)
	e, p := entryOf(who, day), playerOf(who)
	out := "# " + nameOf(who)
	if e == nil {
		out += ufmt.Sprintf("\n\nNo words yet on today's puzzle, #%d.\n\n", puzzle.Number)
	} else {
		out += ufmt.Sprintf(" the %s\n\nToday, #%d: **%d of %d words**, **%s** of %d",
			hive.RankOf(e.score, puzzle.MaxScore).Name, puzzle.Number, e.count(), puzzle.Words, count(e.score, "point"), puzzle.MaxScore)
		if e.pangrams > 0 {
			out += ", " + count(e.pangrams, "pangram")
		}
		out += ".\n\n" + toNextRank(e.score, puzzle.MaxScore) + "\n\n"
	}
	if p != nil {
		streak := p.streakOn(day)
		out += ufmt.Sprintf("Streak **%d** (best %d) · %s played", streak, p.best, count(p.played, "day"))
		if e == nil && streak > 0 {
			out += " · play today to keep it"
		}
		out += "\n\n"
	}
	if e != nil {
		out += "Share: `" + shareLine(puzzle, e, p.streakOn(day)) + "`\n\n"
	}
	return out + nav()
}

// toNextRank says how many points the next rank needs.
func toNextRank(score, max int) string {
	for _, r := range hive.Ranks() {
		// RankOf grants r once score*100 >= MinPercent*max.
		if need := (r.MinPercent*max + 99) / 100; need > score {
			return ufmt.Sprintf("**%s** to %s.", count(need-score, "point"), r.Name)
		}
	}
	return "Top rank reached."
}

// renderDay shows one puzzle's letters, board and pangram finders. Once the
// day is over it also lists every answer. Its cost does not grow with the
// number of players: the board keeps 10 rows and a finder count.
func renderDay(arg string) string {
	n, err := strconv.Atoi(arg)
	if err != nil || n < 1 {
		return "# Not found\n\nUse day/<puzzle number>.\n\n" + nav()
	}
	day, now := n-1, today()
	out := ufmt.Sprintf("# Spellcask #%d\n\n", n)
	if day > now {
		return out + "This puzzle has not opened yet.\n\n" + dayLinks(n, now) + nav()
	}
	p, b := hive.ForDay(day), viewBoard(day)
	out += ufmt.Sprintf("Letters: %s · %s · max score %d · %s\n\n## Board\n\n",
		letters(p), count(p.Words, "word"), p.MaxScore, count(b.players, "player"))
	if len(b.top) == 0 {
		out += "Nobody played this day.\n"
	} else {
		out += boardTable(b, p)
	}
	out += "\n## Pangrams\n\n" + finders(b, day < now)
	if day < now {
		out += "\n## Answers\n\n" + answerList(p) + "\n"
	}
	return out + "\n" + dayLinks(n, now) + nav()
}

// letters writes the hive as text, center letter first and in bold.
func letters(p hive.Puzzle) string {
	out := "**" + strings.ToUpper(string(p.Center)) + "**"
	for _, l := range strings.ToUpper(p.Outer) {
		out += " " + string(l)
	}
	return out
}

// finders credits the first finder of each pangram. While the day is open
// it gives only the pangram's length, so the page does not spoil it.
func finders(b *dayBoard, reveal bool) string {
	if b.finders == 0 {
		return "Nobody found one.\n"
	}
	out := count(b.finders, "player") + " found a pangram.\n\n"
	for _, f := range b.firsts {
		word := ufmt.Sprintf("a %d-letter pangram", len(f.word))
		if reveal {
			word = "**" + strings.ToUpper(f.word) + "**"
		}
		out += "- First to find " + word + ": " + nameOf(f.who) + "\n"
	}
	return out
}

// answerList lists every answer to p, pangrams in bold. It walks all 10,530
// words, so a cheap letter test skips most of them before hive.Check, which
// stays the judge of every word listed. Measured on gnodev: about 0.3B gas,
// against the 3B a Render query may use.
func answerList(p hive.Puzzle) string {
	hiveSet, center := letterSet(p.Letters()), letterSet(string(p.Center))
	var words []string
	wordlist.Each(func(w string) bool {
		if len(w) < hive.MinLen || !fits(w, hiveSet, center) {
			return false
		}
		if _, pangram, err := hive.Check(p, w); err == nil {
			if pangram {
				w = "**" + w + "**"
			}
			words = append(words, w)
		}
		return false
	})
	return strings.Join(words, ", ")
}

// letterSet has one bit per lowercase letter in s.
func letterSet(s string) uint32 {
	var set uint32
	for i := 0; i < len(s); i++ {
		set |= 1 << (s[i] - 'a')
	}
	return set
}

// fits reports whether w uses only letters in set, center among them.
// Word-list words are lowercase a-z.
func fits(w string, set, center uint32) bool {
	found := false
	for i := 0; i < len(w); i++ {
		bit := uint32(1) << (w[i] - 'a')
		if bit&set == 0 {
			return false
		}
		if bit == center {
			found = true
		}
	}
	return found
}

// dayLinks links the previous and next puzzles; the next only once it is open.
func dayLinks(n, now int) string {
	var links []string
	if n > 1 {
		links = append(links, ufmt.Sprintf("[← #%d](%s:day/%d)", n-1, home, n-1))
	}
	if n <= now {
		links = append(links, ufmt.Sprintf("[#%d →](%s:day/%d)", n+1, home, n+1))
	}
	if len(links) == 0 {
		return ""
	}
	return strings.Join(links, " · ") + "\n\n"
}

// shareLine shows progress without revealing words.
func shareLine(p hive.Puzzle, e *entry, streak int) string {
	return ufmt.Sprintf("Spellcask #%d · %s · %d pts · %d pangram%s · streak %d",
		p.Number, hive.RankOf(e.score, p.MaxScore).Name, e.score, e.pangrams, plural(e.pangrams), streak)
}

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

// boardTable has three columns so it fits a phone. A diamond marks pangrams,
// and equal scores share a place.
func boardTable(b *dayBoard, p hive.Puzzle) string {
	if len(b.top) == 0 {
		return "Nobody has scored yet. Be the first.\n"
	}
	out := "| # | Player | Score |\n|---|---|---|\n"
	legend := false
	b.rows(func(place int, r row) {
		mark := ""
		if r.pangrams > 0 {
			mark, legend = " ◆", true
			if r.pangrams > 1 {
				mark += strconv.Itoa(r.pangrams)
			}
		}
		out += ufmt.Sprintf("| %d | [%s](%s:player/%s) | %d · %s%s |\n", place, nameOf(r.who), home, r.who,
			r.score, hive.RankOf(r.score, p.MaxScore).Name, mark)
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

// centerFill is the copper of the center cell.
const centerFill = "#c8743a"

// hiveSVG draws the seven letters as hexagons, center letter highlighted.
func hiveSVG(p hive.Puzzle) string {
	cell := [7][2]int{{0, 0}, {72, 0}, {36, 62}, {-36, 62}, {-72, 0}, {-36, -62}, {36, -62}}
	c := svg.NewCanvas(300, 280).WithViewBox(0, 0, 300, 280)
	for i, l := range strings.ToUpper(p.Letters()) {
		x, y := 150+cell[i][0], 140+cell[i][1]
		fill := "#f3e3c0"
		if i == 0 {
			fill = centerFill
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
