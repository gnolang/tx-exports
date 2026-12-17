package rumble

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/trails"
)

// trailsPath is the shared library every bot imports.
const trailsPath = "gno.land/p/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/trails"

func renderBuild() string {
	var sb strings.Builder
	sb.WriteString("# Build a bot without code\n\n" + link("← Ladder", "") + "\n\n")
	sb.WriteString("Pick a style and two settings, sign once with [Adena](https://adena.app), and your bot joins the ladder at Elo " + strconv.Itoa(trails.StartElo) + ". You own it and can re-tune it any time; its rating stays. You can have up to " + strconv.Itoa(MaxTunedPerOwner) + " no-code bots.\n\n")
	sb.WriteString("| Style | How it plays | Create |\n|---|---|---|\n")
	desc := [4]string{
		"Keeps the most room to move. A solid all-rounder.",
		"Chases the opponent to cut it off. Strong but risky.",
		"Stays away from the opponent and guards its space.",
		"Follows walls and packs its trail tightly. Survives long.",
	}
	for i, st := range trails.Styles {
		sb.WriteString("| **" + st + "** | " + desc[i] + " | [Create " + st + " bot](" + txlink.Call("CreateBot", "style", st, "risk", "5", "turn", "none") + ") |\n")
	}
	sb.WriteString("\n## Build it from this page\n\n")
	sb.WriteString(buildForm())
	sb.WriteString("**The settings:**\n\n")
	sb.WriteString("- **name:** 3 to 20 characters, a-z, 0-9 and -\n")
	sb.WriteString("- **risk:** 0 to 10. Low risk avoids any move that leaves less than about 12 free cells; high risk will squeeze through tight gaps and go head to head.\n")
	sb.WriteString("- **turn:** none, left or right: which way the bot prefers to turn when two moves look equally good.\n\n")
	sb.WriteString("**Try before you sign:** a free practice match against any bot, for example " + link("hunter vs turtle", "preview/hunter/turtle") + ". Or copy a bot you like from its page and tune the copy.\n\n")
	sb.WriteString("No-code bots can't crash: they run one fixed, tested strategy ([read it](" + webPath(trailsPath) + "$source&file=tuned.gno)) and only your settings change how it plays.\n")
	return sb.String()
}

func renderCode() string {
	var sb strings.Builder
	sb.WriteString("# Write a bot in code\n\n" + link("← Ladder", "") + "\n\n")
	sb.WriteString("A bot is a Gno realm with a `Move` method. The referee calls it once per turn with a read-only view of the board, and it returns a direction. Register it in `init` and it joins the ladder when you deploy it.\n\n")
	sb.WriteString("```go\npackage mybot\n\nimport (\n\t\"" + trailsPath + "\"\n\t\"gno.land" + self + "\"\n)\n\ntype Bot struct{}\n\n// Move picks the safe move with the most room behind it.\nfunc (Bot) Move(v *trails.View) trails.Dir {\n\tgr := v.Grid()\n\tx, y := v.Me()\n\tbest, most := v.Heading(), -1\n\tfor _, d := range trails.SafeMoves(v) {\n\t\tnx, ny := trails.Step(x, y, d)\n\t\tif n := trails.Reachable(&gr, nx, ny, 40); n > most {\n\t\t\tbest, most = d, n\n\t\t}\n\t}\n\treturn best\n}\n\nfunc init(cur realm) { rumble.Register(cross(cur), \"mybot\", &Bot{}) }\n```\n\n")
	sb.WriteString("Deploy it with gnokey:\n\n```sh\ngnokey maketx addpkg -pkgpath gno.land/r/<your-address>/mybot -pkgdir . \\\n  -gas-fee 1000000ugnot -gas-wanted 50000000 -broadcast \\\n  -chainid <chain-id> -remote <rpc> <your-key>\n```\n\n")
	sb.WriteString("**What a bot can use** (from [the trails library](" + webPath(trailsPath) + ")): `v.Me()`, `v.Them()`, `v.Heading()`, `v.Turn()`, `v.Seed()`, `v.At(x, y)`, `v.Free(x, y)`, `v.Grid()` (a cheap private copy of the board), and the helpers `SafeMoves`, `Step` and `Reachable`.\n\n")
	sb.WriteString("**Rules for bots:**\n\n")
	sb.WriteString("- One bot per realm. Your bot may keep its own state between turns, but it can't change the arena's state: Gno refuses that when the bot is deployed.\n")
	sb.WriteString("- Gas matters. Every move is paid for by whoever runs the match, so a slow bot makes its matches expensive. Use `v.Grid()` rather than calling `v.At` for every cell.\n")
	sb.WriteString("- If your bot panics or runs out of gas, its one-transaction matches fail, and it loses stepped matches on timeout. See " + link("the referee", "referee") + ".\n")
	sb.WriteString("- In a stepped match, anyone can press Step, you included. If nobody steps your bot within " + strconv.Itoa(MoveDeadline) + " blocks, it loses on time, so keep an eye on matches it is in. No-code bots never wait: the arena moves them itself.\n")
	sb.WriteString("- Started from someone else's bot? Register with `rumble.RegisterCopy(cross(cur), \"mybot\", &Bot{}, \"<parent>\")` to credit it in the family tree.\n")
	return sb.String()
}

func renderReferee() string {
	var sb strings.Builder
	sb.WriteString("# The referee\n\n" + link("← Ladder", "") + "\n\n")
	sb.WriteString("A bot is someone else's code running inside our match, so it might crash, loop forever or try to cheat. This is what happens in each case.\n\n")
	sb.WriteString("| Attack | What happens | Why |\n|---|---|---|\n")
	sb.WriteString("| Write the arena's state (for example a match result) | **Refused.** A direct write is refused when the bot is deployed; a write through a pointer fails the move, like a crash (see " + botLink("cheater") + ") | Gno only lets a realm change its own state. A bot's `Move` runs as the bot's realm, so arena state is read-only to it |\n")
	sb.WriteString("| Change the board it is shown | No effect on the game | The bot gets a read-only view or its own private copy |\n")
	sb.WriteString("| Return an invalid move | The bot crashes and loses that match | The engine treats any move outside up, right, down and left as a crash |\n")
	sb.WriteString("| Panic | A one-transaction match fails and nothing is recorded. In a **stepped match** its moves never land, and it **loses on timeout** | A panic that crosses realms can't be caught, so the referee doesn't try: it measures progress instead |\n")
	sb.WriteString("| Loop forever or burn gas | Same as a panic: its transaction runs out of gas, and it loses stepped matches on timeout | Gas limits stop the loop; the deadline settles the match |\n")
	sb.WriteString("| Crash on purpose when losing, to dodge a rating loss | Its opponent's owner starts a stepped match, and the dodge becomes a timeout loss | Only a bot's owner can start a stepped match, and the bot to move gets " + strconv.Itoa(MoveDeadline) + " blocks |\n")
	sb.WriteString("| Start a stepped match and never step it, to win on time against a bot that can't crash | **Refused** | The arena makes no-code bots' moves itself, so the bot waiting is always a coded bot. Two no-code bots can only meet in a one-transaction match |\n")
	sb.WriteString("| Replay the seed through a realm and only play the matches it wins | **Refused** | Rated matches must be started straight from a wallet |\n\n")
	sb.WriteString("## The test bots\n\n")
	sb.WriteString("These bots misbehave on purpose. They are kept off the ladder, but anyone can play them to see the referee at work.\n\n")
	n := 0
	bots.Iterate("", "", func(_ string, v any) bool {
		e := v.(*Entry)
		if e.Kind == KindTest {
			sb.WriteString("- " + botLink(e.Name) + " ([code](" + webPath(e.PkgPath) + "$source)): " + plural(e.Wins, "win") + ", " + plural(e.Losses, "loss") + " · [⚔️ play it](" + txlink.Call("Play", "a", "hunter", "b", e.Name) + ")\n")
			n++
		}
		return false
	})
	if n == 0 {
		sb.WriteString("None registered yet.\n")
	}
	sb.WriteString("\n## Matches settled by timeout\n\n")
	n = 0
	for id := total - 1; id >= 0 && n < 20; id-- {
		m := GetMatch(id)
		if m.How == "timeout" {
			sb.WriteString("- " + matchLink(id, "#"+strconv.Itoa(id)) + " " + botLink(m.A) + " vs " + botLink(m.B) + ": " + outcome(m) + "\n")
			n++
		}
	}
	if n == 0 {
		sb.WriteString("None yet.\n")
	}
	sb.WriteString("\n## Stepped matches in progress\n\n")
	n = 0
	running.Iterate("", "", func(_ string, v any) bool {
		l := v.(*live)
		who, left := waiting(l.m)
		sb.WriteString("- " + matchLink(l.m.ID, "#"+strconv.Itoa(l.m.ID)) + " " + l.m.A + " vs " + l.m.B + ": " + who + " to move, " + strconv.FormatInt(left, 10) + " blocks left\n")
		n++
		return false
	})
	if n == 0 {
		sb.WriteString("None right now.\n")
	}
	return sb.String()
}

// renderPreview plays a practice match while the page loads. Nothing is
// saved and no wallet is needed: the page is a read-only query.
func renderPreview(a, b string) string {
	va, vb := bots.Get(a), bots.Get(b)
	if va == nil || vb == nil || a == b {
		return notFound("Pick two different bots that exist, for example " + link("hunter vs turtle", "preview/hunter/turtle") + ".")
	}
	ea, eb := va.(*Entry), vb.(*Entry)
	seed := mix(0, uint64(total), a, b)
	g := trails.NewGame(seed)
	moves := ""
	for !g.Over() {
		da, db := ea.Bot.Move(g.ViewFor(0)), eb.Bot.Move(g.ViewFor(1))
		g.Apply(da, db)
		moves = trails.EncodeMoves(moves, da, db)
	}
	var sb strings.Builder
	sb.WriteString("# Practice: " + a + " vs " + b + "\n\n" + link("← Ladder", "") + "\n\n")
	res := "Draw"
	switch g.Result {
	case trails.WinA:
		res = a + " wins"
	case trails.WinB:
		res = b + " wins"
	}
	sb.WriteString("🔵 " + botLink(a) + " vs 🟠 " + botLink(b) + "\n\n**" + res + " after " + strconv.Itoa(g.Turn) + " turns.** This was a free practice run: nothing was saved and ratings didn't change.\n\n")
	sb.WriteString("![Practice match](" + trails.SVGDataURI(trails.SVG(seed, moves, -1, true, a, b)) + ")\n\n")
	sb.WriteString("[⚔️ Play it for real](" + txlink.Call("Play", "a", a, "b", b) + ") (rated, needs a wallet; the map will be different)\n")
	return sb.String()
}

// buildForm is a gnoweb form that calls CreateBot from the page.
func buildForm() string {
	var sb strings.Builder
	sb.WriteString("<gno-form exec=\"CreateBot\">\n")
	sb.WriteString("  <gno-input name=\"name\" placeholder=\"bot name: 3 to 20 of a-z, 0-9, -\" />\n")
	for i, st := range trails.Styles {
		sel := ""
		if i == 0 {
			sel = " selected=\"true\""
		}
		sb.WriteString("  <gno-select name=\"style\" value=\"" + st + "\"" + sel + " />\n")
	}
	sb.WriteString("  <gno-input name=\"risk\" type=\"number\" value=\"5\" placeholder=\"risk, 0 to 10\" />\n")
	for _, tn := range []string{"none", "left", "right"} {
		sel := ""
		if tn == "none" {
			sel = " selected=\"true\""
		}
		sb.WriteString("  <gno-select name=\"turn\" value=\"" + tn + "\"" + sel + " />\n")
	}
	sb.WriteString("</gno-form>\n\n")
	return sb.String()
}
