package brewery

import (
	"strconv"
	"strings"

	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/hive/v1"
	"gno.land/r/sys/users"
)

const (
	home     = "/r/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/brewery/v1"
	daily    = "/r/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/spellcask/v4"
	brewForm = home + "$help#func-Brew"
	playForm = home + "$help#func-Play"
	tipForm  = home + "$help#func-Tip"
)

// shown is how many brews the home page lists, newest first.
const shown = 20

// Render serves "" (the list of brews) and "brew/<number>".
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "brew/"):
		return renderBrew(strings.TrimPrefix(path, "brew/"))
	}
	return "# Not found\n\nThe brewery has no such page.\n\n" + nav()
}

func nav() string {
	return "[All brews](" + home + ") · [Brew a hive](" + brewForm + ") · [Today's Spellcask](" + daily + ")\n"
}

func renderHome() string {
	out := "# The Spellcask Brewery\n\n" +
		"Brew your own [Spellcask](" + daily + ") hive and challenge other players. " +
		"Every hive is checked against the same word list and scored by the same rules as the daily puzzle.\n\n" +
		"## How it works\n\n" +
		"1. **Brew** a hive: pick a center letter and six others. The brewery counts its words and accepts it if it has at least 10 words and a pangram. One brew per player per day.\n" +
		"2. **Play** any brew by its number: type words, press **Execute**, approve in Adena.\n" +
		"3. **Tip** a brewer you enjoyed: attach GNOT to a tip and the brewery forwards all of it to them.\n\n" +
		"## [Brew a hive](" + brewForm + ")\n\n"
	n := brews.Size()
	if n == 0 {
		return out + "No hives brewed yet. Be the first.\n\n" + nav()
	}
	out += "## Brews\n\n| # | Letters | Brewer | Words | Max | Players | Tips |\n|---|---|---|---|---|---|---|\n"
	for i := n; i > 0 && i > n-shown; i-- {
		b := brewOf(i)
		p := b.puzzle
		out += ufmt.Sprintf("| [#%d](%s:brew/%d) | %s | %s | %d | %d | %d | %s GNOT |\n",
			i, home, i, letters(p), nameOf(b.brewer), p.Words, p.MaxScore, b.players, gnot(b.tips))
	}
	if n > shown {
		out += ufmt.Sprintf("\nShowing the newest %d of %d brews. Open any one at `:brew/<number>`.\n", shown, n)
	}
	return out + "\n" + nav()
}

func renderBrew(arg string) string {
	n, err := strconv.Atoi(arg)
	b := brewOf(n)
	if err != nil || b == nil {
		return "# No such brew\n\nThere is no brew with that number.\n\n" + nav()
	}
	p := b.puzzle
	out := ufmt.Sprintf("# Brew #%d\n\nBrewed by %s. Letters: %s · %d words · max score %d · %s\n\n",
		n, nameOf(b.brewer), letters(p), p.Words, p.MaxScore, count(b.players, "player"))
	out += hiveSVG(p) + "\n\n"
	out += ufmt.Sprintf("**[Play brew #%d](%s)**: enter %d as the brew number, then your words. ", n, playForm, n)
	out += ufmt.Sprintf("**[Tip the brewer](%s)**: enter %d and attach GNOT.", tipForm, n)
	if b.tippers > 0 {
		out += ufmt.Sprintf(" Tipped %s GNOT so far, by %s.", gnot(b.tips), count(b.tippers, "tip"))
	}
	out += "\n\n## Board\n\n"
	if len(b.top) == 0 {
		out += "Nobody has scored yet.\n\n"
	} else {
		out += "| # | Player | Score |\n|---|---|---|\n"
		place := 0
		for i, r := range b.top {
			if i == 0 || r.score != b.top[i-1].score {
				place = i + 1
			}
			out += ufmt.Sprintf("| %d | %s | %d · %s |\n", place, nameOf(r.who), r.score, hive.RankOf(r.score, p.MaxScore).Name)
		}
		out += "\n"
	}
	return out + nav()
}

// letters shows the center letter in bold, then the others.
func letters(p hive.Puzzle) string {
	return "**" + strings.ToUpper(string(p.Center)) + "** " + strings.ToUpper(strings.Join(strings.Split(p.Outer, ""), " "))
}

func count(n int, noun string) string { return ufmt.Sprintf("%d %s%s", n, noun, plural(n)) }

func nameOf(a address) string {
	if u := users.ResolveAddress(a); u != nil {
		return u.Name()
	}
	s := a.String()
	if len(s) <= 13 {
		return s
	}
	return s[:6] + "..." + s[len(s)-4:]
}

// hiveSVG draws the seven letters as hexagons, center letter in copper, as
// on the daily puzzle's page.
func hiveSVG(p hive.Puzzle) string {
	cell := [7][2]int{{0, 0}, {72, 0}, {36, 62}, {-36, 62}, {-72, 0}, {-36, -62}, {36, -62}}
	c := svg.NewCanvas(300, 280).WithViewBox(0, 0, 300, 280)
	for i, l := range strings.ToUpper(p.Letters()) {
		x, y := 150+cell[i][0], 140+cell[i][1]
		fill := "#f3e3c0"
		if i == 0 {
			fill = "#c8743a"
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
