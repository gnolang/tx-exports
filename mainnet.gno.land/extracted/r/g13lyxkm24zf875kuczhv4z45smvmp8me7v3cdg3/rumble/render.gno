package rumble

import (
	"strconv"
	"strings"

	"gno.land/p/moul/realmpath/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/trails"
)

var self string // this realm's gnoweb path, e.g. /r/ns/rumble

func webPath(pkg string) string {
	if i := strings.Index(pkg, "/"); i >= 0 {
		return pkg[i:]
	}
	return pkg
}

// Render serves every page in gnoweb:
//
//	""                   home: start here, ladder, latest matches
//	"bot/<name>"         a bot's profile, badges and family tree
//	"match/<id>?t=<n>"   a replay, turn by turn
//	"preview/<a>/<b>"    a free practice match, nothing saved, no wallet
//	"build"              build a bot without code
//	"code"               write a bot in code
//	"referee"            how the referee handles broken bots, with proof
func Render(path string) string {
	req := realmpath.Parse(path)
	parts := strings.Split(strings.Trim(req.Path, "/"), "/")
	switch {
	case len(parts) == 2 && parts[0] == "bot":
		return renderBot(parts[1])
	case len(parts) == 2 && parts[0] == "match":
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return notFound("That match number isn't valid.")
		}
		t := -1
		if s := req.Query.Get("t"); s != "" {
			t, _ = strconv.Atoi(s)
		}
		return renderMatch(id, t)
	case len(parts) == 3 && parts[0] == "preview":
		return renderPreview(parts[1], parts[2])
	case parts[0] == "build":
		return renderBuild()
	case parts[0] == "code":
		return renderCode()
	case parts[0] == "referee":
		return renderReferee()
	}
	return renderHome()
}

func notFound(msg string) string {
	return "# Not found\n\n" + msg + "\n\n[← Back to the ladder](" + self + ")\n"
}

func link(text, sub string) string { return "[" + text + "](" + self + ":" + sub + ")" }

func botLink(name string) string { return link(name, "bot/"+name) }

func matchLink(id int, text string) string { return link(text, "match/"+strconv.Itoa(id)) }

func ladder() []*Entry {
	var out []*Entry
	bots.Iterate("", "", func(_ string, v any) bool {
		if e := v.(*Entry); e.Kind != KindTest {
			out = append(out, e)
		}
		return false
	})
	for i := 1; i < len(out); i++ { // insertion sort: the ladder is small
		for j := i; j > 0 && ahead(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func badges(e *Entry) string {
	s := ""
	for i := 0; i < badgeCount; i++ {
		if e.Badges&(1<<i) != 0 {
			s += badgeInfo[i][0]
		}
	}
	return s
}

func kindIcon(e *Entry) string {
	if e.Kind == KindCode || e.Kind == KindTest {
		return "[📜](" + webPath(e.PkgPath) + "$source)"
	}
	return "🧩"
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Realm Rumble\n\n")
	lad := ladder()
	// the banner plays the longest recent match that someone won
	var star *Match
	for id := total - 1; id >= 0 && id >= total-10; id-- {
		m := GetMatch(id)
		if m.How == "" && m.Result != trails.Draw && (star == nil || len(m.Moves) > len(star.Moves)) {
			star = m
		}
	}
	facts := []string{plural(len(lad), "bot") + " on the ladder", plural(total, "match") + " played on-chain"}
	if len(lad) > 0 {
		facts = append(facts, "Leader: "+lad[0].Name+" · Elo "+strconv.Itoa(lad[0].Elo))
	}
	if star != nil {
		sb.WriteString("![Realm Rumble](" + trails.SVGDataURI(trails.Banner(facts, star.Seed, star.Moves, star.A, star.B)) + ")\n\n")
		sb.WriteString("*Now playing: " + matchLink(star.ID, "match #"+strconv.Itoa(star.ID)) + ", " + outcome(star) + ".*\n\n")
	} else {
		sb.WriteString("![Realm Rumble](" + trails.SVGDataURI(trails.Banner(facts, 1, "", "", "")) + ")\n\n")
	}
	watch := "preview/hunter/turtle" // no match yet: a free practice run
	if total > 0 {
		watch = "match/" + strconv.Itoa(total-1)
	}
	sb.WriteString("**Start here:** " + link("👀 Watch a match", watch) +
		" · " + link("🧩 Build a bot without code", "build") + " · " + link("⌨️ Write a bot in code", "code") + "\n\n")
	sb.WriteString(plural(len(lad), "bot") + " on the ladder · " + plural(total, "match") + " played · " + link("how the referee handles broken bots", "referee") + "\n\n")

	sb.WriteString("## Ladder\n\n")
	sb.WriteString("| # | Bot | Rank | Elo | Pts | W-L-D |\n|---|---|---|---|---|---|\n")
	for i, e := range lad {
		name := botLink(e.Name) + " " + kindIcon(e)
		if b := badges(e); b != "" {
			name += " " + b
		}
		place := strconv.Itoa(i + 1)
		if i < 3 && e.Wins > 0 {
			place = []string{"🥇", "🥈", "🥉"}[i]
		}
		sb.WriteString("| " + place + " | " + name + " | " + Title(e.Elo) + " | **" + strconv.Itoa(e.Elo) + "** | " +
			strconv.Itoa(e.Points) + " | " + strconv.Itoa(e.Wins) + "-" + strconv.Itoa(e.Losses) + "-" + strconv.Itoa(e.Draw) + " |\n")
	}
	sb.WriteString("\n📜 coded bot (source is public) · 🧩 no-code bot · ")
	if len(lad) > 0 {
		sb.WriteString("open any bot's page to challenge it, or [⚔️ challenge the leader](" + txlink.Call("Play", "b", lad[0].Name) + ")\n")
	}

	sb.WriteString("\n## Latest matches\n\n")
	if total == 0 {
		sb.WriteString("No matches yet. " + link("Try a free practice match", "preview/hunter/turtle") + ".\n")
	}
	for id := total - 1; id >= 0 && id >= total-10; id-- {
		m := GetMatch(id)
		sb.WriteString("- " + matchLink(id, "#"+strconv.Itoa(id)) + " " + botLink(m.A) + " vs " + botLink(m.B) + ": " + outcome(m) + "\n")
	}

	sb.WriteString("\n## Play a match\n\n")
	sb.WriteString("Watching needs no wallet. To play a rated match, type two bot names in the form below and sign it, or use [▶️ Play](" + txlink.Call("Play") + ") with [Adena](https://adena.app). Or try it free first: open `" + self + ":preview/<bot>/<bot>`, for example " + link("hunter vs turtle", "preview/hunter/turtle") + ".\n\n")
	a, b := "hunter", "turtle"
	if len(lad) > 1 {
		a, b = lad[1].Name, lad[0].Name
	}
	sb.WriteString(playForm(a, b))
	sb.WriteString("**Trails rules:** an 11×11 board. Both bots move at the same time and leave a wall behind them. Hit a wall, a trail or the edge and you crash. The last bot moving wins; crashing together, or both still moving after " + strconv.Itoa(trails.MaxTurns) + " turns, is a draw. Each match gets a new mirrored map, so neither side has an edge.\n")
	return sb.String()
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}

func renderBot(name string) string {
	v := bots.Get(name)
	if v == nil {
		return notFound("No bot is called " + name + ".")
	}
	e := v.(*Entry)
	var sb strings.Builder
	sb.WriteString("# " + e.Name + "\n\n" + link("← Ladder", "") + "\n\n")
	place := "rank #" + strconv.Itoa(oppRank(e))
	if e.Kind == KindTest {
		place = "off the ladder"
	}
	sb.WriteString("**" + Title(e.Elo) + "** · Elo **" + strconv.Itoa(e.Elo) + "** (best " + strconv.Itoa(e.Best) + ") · " + place +
		" · " + plural(e.Points, "point") + " · " + plural(e.Wins, "win") + ", " + plural(e.Losses, "loss") + ", " + plural(e.Draw, "draw") + "\n\n")
	switch e.Kind {
	case KindTest:
		sb.WriteString("A **test bot** that misbehaves on purpose, to show what the " + link("referee", "referee") + " does with it. Its code is in realm [" + e.PkgPath + "](" + webPath(e.PkgPath) + "): **[read it](" + webPath(e.PkgPath) + "$source)**.\n\n")
	case KindCode:
		sb.WriteString("A coded bot in realm [" + e.PkgPath + "](" + webPath(e.PkgPath) + "). **[Read its strategy](" + webPath(e.PkgPath) + "$source)**: the code is public.\n\n")
	default:
		sb.WriteString("A no-code bot: **" + e.Settings.String() + "**. It runs the shared [Tuned strategy](" + webPath(trailsPath) + "$source&file=tuned.gno) with these settings.\n\n")
		sb.WriteString("[Copy this bot](" + txlink.Call("CopyBot", "parent", e.Name) + ")")
		if e.Kind == KindTuned {
			sb.WriteString(" · [Tune it (owner only)](" + txlink.Call("TuneBot", "name", e.Name, "style", e.Settings.Style.String(), "risk", strconv.Itoa(e.Settings.Risk)) + ")")
		}
		sb.WriteString("\n\n")
	}
	sb.WriteString("Owner: `" + e.Owner.String() + "` · joined at block " + strconv.FormatInt(e.Joined, 10) + "\n\n")

	sb.WriteString("## Badges\n\n")
	has := false
	for i := 0; i < badgeCount; i++ {
		if e.Badges&(1<<i) != 0 {
			sb.WriteString("- " + badgeInfo[i][0] + " " + badgeInfo[i][1] + "\n")
			has = true
		}
	}
	if !has {
		sb.WriteString("None yet.\n")
	}

	sb.WriteString("\n## Family tree\n\n")
	if e.Parent != "" {
		how := "copied from"
		if e.Declared {
			how = "code copied from (declared by its author)"
		}
		sb.WriteString("- " + how + " " + botLink(e.Parent) + "\n")
	}
	kids := 0
	bots.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Entry)
		if c.Parent == e.Name {
			sb.WriteString("- parent of " + botLink(c.Name) + "\n")
			kids++
		}
		return false
	})
	if e.Parent == "" && kids == 0 {
		sb.WriteString("An original: no parent and no copies yet.\n")
	}

	sb.WriteString("\n## Challenge\n\n")
	if e.Kind != KindTest {
		rival := "hunter"
		if lad := ladder(); len(lad) > 0 && lad[0].Name != e.Name {
			rival = lad[0].Name
		} else if e.Name == "hunter" {
			rival = "turtle"
		}
		sb.WriteString(playForm(e.Name, rival))
	}
	n := 0
	for _, o := range ladder() {
		if o.Name == e.Name || n >= 6 {
			continue
		}
		sb.WriteString("- vs " + botLink(o.Name) + ": [⚔️ rated match](" + txlink.Call("Play", "a", e.Name, "b", o.Name) + ") · " + link("free preview", "preview/"+e.Name+"/"+o.Name) + "\n")
		n++
	}

	sb.WriteString("\n## Recent matches\n\n")
	if len(e.Recent) == 0 {
		sb.WriteString("None yet.\n")
	}
	for i := len(e.Recent) - 1; i >= 0; i-- {
		m := GetMatch(e.Recent[i])
		opp := m.B
		if opp == e.Name {
			opp = m.A
		}
		sb.WriteString("- " + matchLink(m.ID, "#"+strconv.Itoa(m.ID)) + " vs " + botLink(opp) + ": " + outcome(m) + "\n")
	}
	return sb.String()
}

func renderMatch(id, t int) string {
	if id < 0 || id >= total {
		return notFound("There is no match #" + strconv.Itoa(id) + " yet.")
	}
	m := GetMatch(id)
	turns := len(m.Moves)
	animate := t < 0 // no turn asked for: show the whole match playing
	if t < 0 || t > turns {
		t = turns
	}
	g := trails.Replay(m.Seed, m.Moves, t)
	if t == turns && m.How == "timeout" {
		g.Result = m.Result
	}
	var sb strings.Builder
	sb.WriteString("# Match #" + strconv.Itoa(id) + "\n\n" + link("← Ladder", "") + "\n\n")
	sb.WriteString("🔵 " + botLink(m.A) + " (" + strconv.Itoa(m.EloA[0]) + ") vs 🟠 " + botLink(m.B) + " (" + strconv.Itoa(m.EloB[0]) + ")\n\n")
	sb.WriteString("**" + outcome(m) + "**")
	if m.How != "pending" {
		sb.WriteString(" · Elo " + m.A + " " + delta(m.EloA) + ", " + m.B + " " + delta(m.EloB))
	}
	sb.WriteString("\n\n![Match #" + strconv.Itoa(id) + "](" + trails.SVGDataURI(trails.SVG(m.Seed, m.Moves, t, animate, m.A, m.B)) + ")\n\n")
	nav := func(to int, label string) string {
		return link(label, "match/"+strconv.Itoa(id)+"?t="+strconv.Itoa(to))
	}
	if animate {
		sb.WriteString("▶️ The whole match, on a loop (" + plural(turns, "turn") + ").")
		if turns > 0 {
			sb.WriteString(" Step through it: " + nav(0, "⏮ start") + " · " + nav(turns, "end ⏭"))
		}
		sb.WriteString("\n\n")
	} else {
		sb.WriteString("**Turn " + strconv.Itoa(t) + " of " + strconv.Itoa(turns) + "** · " + link("▶️ watch it play", "match/"+strconv.Itoa(id)) + "\n\n")
	}
	var navs []string
	if t > 0 {
		navs = append(navs, nav(0, "⏮ start"), nav(t-1, "◀ back"))
	}
	if t < turns {
		navs = append(navs, nav(t+1, "next ▶"), nav(turns, "end ⏭"))
	}
	if !animate {
		sb.WriteString(strings.Join(navs, " · ") + "\n\n")
	}
	if m.How == "pending" {
		who, left := waiting(m)
		sb.WriteString("This is a stepped match: one bot move per transaction. **" + who + "** to move")
		if left >= 0 {
			sb.WriteString(", " + strconv.FormatInt(left, 10) + " blocks left before a timeout can be claimed")
		}
		sb.WriteString(".\n\n[Step](" + txlink.Call("Step", "id", strconv.Itoa(id)) + ") · [Claim timeout](" + txlink.Call("Claim", "id", strconv.Itoa(id)) + ")\n\n")
	}
	if m.How != "pending" && m.Result != trails.Draw {
		w := m.A
		if m.Result == trails.WinB {
			w = m.B
		}
		sb.WriteString("**Share it:** `My bot " + w + " just won match #" + strconv.Itoa(id) + " on Realm Rumble, a game on gno.land where the players are programs. Watch the replay: " + self + ":match/" + strconv.Itoa(id) + "`\n\n")
	}
	sb.WriteString("Block " + strconv.FormatInt(m.Height, 10) + " · map seed " + strconv.FormatUint(m.Seed, 36) + "\n")
	return sb.String()
}

func delta(e [2]int) string {
	d := e[1] - e[0]
	if d >= 0 {
		return "+" + strconv.Itoa(d)
	}
	return strconv.Itoa(d)
}

// plural writes "1 win", "2 wins", "1 loss", "3 losses".
func plural(n int, word string) string {
	s := strconv.Itoa(n) + " " + word
	if n != 1 {
		if strings.HasSuffix(word, "s") || strings.HasSuffix(word, "ch") {
			return s + "es"
		}
		return s + "s"
	}
	return s
}

// playForm is a gnoweb form that calls Play from the page: gnoweb shows the
// fields, a ready gnokey command and an Adena button. Bot names only hold
// a-z, 0-9 and -, so they are safe inside the attribute values.
func playForm(a, b string) string {
	return "<gno-form exec=\"Play\">\n" +
		"  <gno-input name=\"a\" value=\"" + a + "\" placeholder=\"first bot\" />\n" +
		"  <gno-input name=\"b\" value=\"" + b + "\" placeholder=\"second bot\" />\n" +
		"</gno-form>\n\n"
}
