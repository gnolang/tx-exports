package lode

import (
	"strings"
	"time"
)

// AppURL is the web app, where you plan a route with the arrow keys and send it with Adena.
var AppURL = "https://lantern-lode.vercel.app"

// Render draws the realm's pages in gnoweb:
//
//	""             today's cave, the board and how to play
//	"day/<n>"      a past day's cave and board
//	"run/<id>"     one run, its path drawn on the cave
//	"player/<g1>"  a gnome's record
func Render(path string) string {
	switch {
	case path == "":
		return home()
	case strings.HasPrefix(path, "day/"):
		return dayPage(atoi(path[4:]))
	case strings.HasPrefix(path, "run/"):
		return runPage(atoi(path[4:]))
	case strings.HasPrefix(path, "player/"):
		return playerPage(address(path[7:]))
	}
	return "# Not found\n\n[Back to today's cave](" + pkgPath() + ")"
}

func home() string {
	day := Today()
	var b strings.Builder
	b.WriteString("# 🏮 Lantern & Lode\n\n")
	b.WriteString("*A new cave every day, the same for every gnome. Light the way, take the treasure, climb out before the oil runs dry.*\n\n")
	b.WriteString("## " + dateOf(day) + " · Cave #" + itoa(day) + "\n\n")
	b.WriteString(drawCave(Cave(day), nil))
	b.WriteString("\n" + legend() + "\n\n")
	b.WriteString("**[▶ Play in the app](" + AppURL + ")** — plan your route with the arrow keys, then send it with Adena.\n\n")
	b.WriteString("Or send a route right here: **[Submit a route](" + pkgPath() + "$help&func=Submit&route=)** (letters U, D, L, R, e.g. `RRDRRURRD`).\n\n")
	b.WriteString("## Today's board\n\n")
	b.WriteString(boardTable(day, 10))
	runsN, playersN := Totals()
	b.WriteString("\n" + itoa(runsN) + " runs by " + itoa(playersN) + " gnomes so far. ")
	b.WriteString("[Yesterday's cave](" + pkgPath() + ":day/" + itoa(day-1) + ")\n\n")
	b.WriteString(rules())
	return b.String()
}

func dayPage(day int) string {
	var b strings.Builder
	b.WriteString("# Cave #" + itoa(day) + " · " + dateOf(day) + "\n\n")
	b.WriteString(drawCave(Cave(day), nil) + "\n" + legend() + "\n\n## Board\n\n" + boardTable(day, 50))
	b.WriteString("\n[◀ Day before](" + pkgPath() + ":day/" + itoa(day-1) + ")")
	if day < Today() {
		b.WriteString(" · [Day after ▶](" + pkgPath() + ":day/" + itoa(day+1) + ")")
	}
	b.WriteString(" · [Today](" + pkgPath() + ")\n")
	return b.String()
}

func runPage(id int) string {
	r := GetRun(id)
	if r == nil {
		return "# Run not found\n\n[Back to today's cave](" + pkgPath() + ")"
	}
	res, _ := Simulate(Cave(r.Day), r.Route)
	var b strings.Builder
	b.WriteString("# Run #" + itoa(r.ID) + " · Cave #" + itoa(r.Day) + "\n\n")
	b.WriteString("By [" + short(r.Player) + "](" + pkgPath() + ":player/" + string(r.Player) + ") · ")
	if r.Status == Escaped {
		b.WriteString("**escaped with " + itoa(r.Score) + " points** (" + itoa(r.Treasure) + " treasure + " + itoa(r.Oil) + " oil × 2)\n\n")
	} else {
		b.WriteString("**the lantern went out** — no score\n\n")
	}
	b.WriteString(drawCave(Cave(r.Day), res.Path) + "\n👣 the path · `" + r.Route + "`\n\n")
	b.WriteString("[Cave #" + itoa(r.Day) + "'s board](" + pkgPath() + ":day/" + itoa(r.Day) + ")\n")
	return b.String()
}

func playerPage(a address) string {
	p := GetPlayer(a)
	if p == nil {
		return "# No runs yet\n\nThis gnome hasn't entered a cave. [Today's cave](" + pkgPath() + ")"
	}
	streak := p.Streak
	if p.LastDay < Today()-1 {
		streak = 0
	}
	var b strings.Builder
	b.WriteString("# Gnome " + short(a) + "\n\n")
	b.WriteString("| Runs | Escapes | Lanterns lost | Best score | Days played | Streak | Best streak |\n|---|---|---|---|---|---|---|\n")
	b.WriteString("| " + itoa(p.Runs) + " | " + itoa(p.Escapes) + " | " + itoa(p.LanternOut) + " | " + itoa(p.Best) + " | " +
		itoa(p.DaysPlayed) + " | " + itoa(streak) + " | " + itoa(p.BestStreak) + " |\n\n[Today's cave](" + pkgPath() + ")\n")
	return b.String()
}

func boardTable(day, limit int) string {
	es := Board(day)
	if len(es) == 0 {
		return "*No one has climbed out yet. Be the first.*\n"
	}
	var b strings.Builder
	b.WriteString("| # | Gnome | Score | Treasure | Oil left | Tries | Run |\n|---|---|---|---|---|---|---|\n")
	for i, e := range es {
		if i >= limit {
			break
		}
		medal := itoa(i + 1)
		switch i {
		case 0:
			medal = "🥇"
		case 1:
			medal = "🥈"
		case 2:
			medal = "🥉"
		}
		score := itoa(e.Score)
		if e.Score == 0 {
			score = "—"
		}
		b.WriteString("| " + medal + " | [" + short(e.Player) + "](" + pkgPath() + ":player/" + string(e.Player) + ") | " + score + " | " +
			itoa(e.Treasure) + " | " + itoa(e.Oil) + " | " + itoa(e.Attempts) + " | [#" + itoa(e.RunID) + "](" + pkgPath() + ":run/" + itoa(e.RunID) + ") |\n")
	}
	return b.String()
}

var glyph = map[byte]string{
	Rock: "🟫", Floor: "⬛", Gem: "💎", Geode: "🔮", Flask: "🏺", Start: "🏮", Exit: "🪜",
}

// drawCave renders the cave as emoji rows; cells on `path` show footprints.
func drawCave(c string, path []int) string {
	on := map[int]bool{}
	for _, i := range path {
		on[i] = true
	}
	var b strings.Builder
	for y := 0; y < H; y++ {
		for x := 0; x < W; x++ {
			i := y*W + x
			t := c[i]
			if on[i] && t != Start && t != Exit {
				if t == Rock {
					b.WriteString("⛏️")
				} else if t == Floor {
					b.WriteString("👣")
				} else {
					b.WriteString("✨")
				}
				continue
			}
			b.WriteString(glyph[t])
		}
		b.WriteString("  \n")
	}
	return b.String()
}

func legend() string {
	return "🏮 start · 🪜 ladder out · 💎 gem +10 · 🔮 geode +30 (in rock: dig) · 🏺 oil +6 · 🟫 rock · ⬛ floor"
}

func rules() string {
	return "## How to play\n\n" +
		"- Your lantern holds **" + itoa(StartOil) + " oil**. Each step costs 1.\n" +
		"- You carry **" + itoa(StartPicks) + " pick swings**. Stepping into rock breaks it, for " + itoa(DigCost) + " oil.\n" +
		"- Step on 💎 for +10, dig out the 🔮 geode for +30, drink from 🏺 for +6 oil.\n" +
		"- End your route on the 🪜 ladder. **Score = treasure + 2 × oil left.**\n" +
		"- Run out of oil and the lantern goes out: no score, but it still counts as a try.\n" +
		"- Your best run of the day counts. Ties go to whoever got there first.\n"
}

func dateOf(day int) string {
	return time.Unix(int64(day)*86400, 0).UTC().Format("Mon 2 Jan 2006")
}

func short(a address) string {
	s := string(a)
	if len(s) <= 12 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func atoi(s string) int {
	n, neg := 0, false
	for i := 0; i < len(s); i++ {
		if i == 0 && s[i] == '-' {
			neg = true
			continue
		}
		if s[i] < '0' || s[i] > '9' {
			return 0
		}
		n = n*10 + int(s[i]-'0')
	}
	if neg {
		return -n
	}
	return n
}

// selfPath is this realm's package path, learned once when the realm is deployed.
var selfPath string

func init(cur realm) {
	selfPath = cur.PkgPath()
}

// pkgPath is this realm's path for links, like "/r/g1.../lode".
func pkgPath() string {
	return strings.TrimPrefix(selfPath, "gno.land")
}
