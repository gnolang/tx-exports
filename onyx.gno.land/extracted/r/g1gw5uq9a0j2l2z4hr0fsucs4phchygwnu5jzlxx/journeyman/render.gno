package journeyman

import (
	"strconv"
	"strings"

	"gno.land/p/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/trialkit"
)

const (
	home    = "/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/journeyman"
	pkgPath = "gno.land/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/journeyman"
	site    = "https://yayguru.github.io/journeyman/"
)

// Render draws the guild hall, a trial page or a player page.
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "trial/"):
		return renderTrial(strings.TrimPrefix(path, "trial/"))
	case strings.HasPrefix(path, "player/"):
		return renderPlayer(strings.TrimPrefix(path, "player/"))
	case path == "recent":
		return renderRecent(recentMax)
	}
	return "# Not found\n\n[Back to the guild hall](" + home + ")\n"
}

func short(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "…" + a[len(a)-4:]
}

func playerLink(a string) string {
	return "[" + short(a) + "](" + home + ":player/" + a + ")"
}

func sourceLink(realmPath string) string {
	p := strings.TrimPrefix(realmPath, "gno.land")
	return "[" + p + "](" + p + "$source)"
}

func renderHome() string {
	var b strings.Builder
	np, na, ns := Stats()
	b.WriteString("# ⚒ Journeyman\n\n")
	b.WriteString("**Learn Gno by shipping it. The chain grades your code.**\n\n")
	b.WriteString("Deploy a realm in your own namespace, hand your functions to this guild, and they are tested inside the transaction with fresh cases every block. Pass trials to climb from Apprentice to Master. Fail, and the board shows you the exact case you got wrong.\n\n")
	b.WriteString("| Players | Attempts | Passes |\n|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(np) + " | " + strconv.Itoa(na) + " | " + strconv.Itoa(ns) + " |\n\n")

	b.WriteString("## How it works\n\n")
	b.WriteString("1. Pick a trial below and copy its starter realm.\n")
	b.WriteString("2. Fix the function, then deploy it under `gno.land/r/<your-address>/...` (`gnokey maketx addpkg` or the playground).\n")
	b.WriteString("3. Call your realm's `Prove` function. Journeyman grades it and returns `PASS` or the first failing case.\n\n")
	b.WriteString("Starter kit, wallet steps and a live board: [" + site + "](" + site + ")\n\n")

	b.WriteString("## Trials\n\n| # | Trial | Teaches | Passed by | First to pass |\n|---|---|---|---|---|\n")
	for _, t := range trialkit.Trials {
		first := "—"
		if f, ok := firsts[t.ID]; ok {
			first = playerLink(f)
		}
		b.WriteString("| " + strconv.Itoa(t.Num) + " | [" + t.Title + "](" + home + ":trial/" + t.ID + ") | " + t.Skill + " | " + strconv.Itoa(len(solvers[t.ID])) + " | " + first + " |\n")
	}

	b.WriteString("\n## Ranks\n\nApprentice: 1 trial · Journeyman: 3 · Artisan: 5 · Master: all " + strconv.Itoa(len(trialkit.Trials)) + "\n\n")

	b.WriteString("## Leaderboard\n\n")
	b.WriteString(renderBoard(20))
	b.WriteString("\n## Latest attempts\n\n")
	b.WriteString(renderRecentTable(8))
	b.WriteString("\n[All recent attempts](" + home + ":recent)\n\n")
	b.WriteString("---\n\nOther realms can read ranks with `journeyman.RankOf(addr)` and `journeyman.HasSolved(addr, \"ledger\")` to gate features for proven builders. Graders live in the reusable package `gno.land/p/" + strings.Split(pkgPath, "/")[2] + "/trialkit`.\n")
	return b.String()
}

type row struct {
	addr   string
	solved int
	last   int64
	tries  int
}

func ranked(limit int) []row {
	rows := []row{}
	for _, a := range order {
		p := players[a]
		var last int64
		for _, s := range p.Solved {
			if s.Height > last {
				last = s.Height
			}
		}
		rows = append(rows, row{addr: a, solved: len(p.Solved), last: last, tries: p.Attempts})
	}
	// more solved first; ties: reached it earlier first; then fewer attempts
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && better(rows[j], rows[j-1]); j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) > limit {
		rows = rows[:limit]
	}
	return rows
}

func better(a, b row) bool {
	if a.solved != b.solved {
		return a.solved > b.solved
	}
	if a.last != b.last {
		return a.last < b.last
	}
	return a.tries < b.tries
}

func renderBoard(limit int) string {
	rows := ranked(limit)
	if len(rows) == 0 {
		return "_No one has entered the guild yet. Be the first._\n"
	}
	var b strings.Builder
	b.WriteString("| # | Player | Rank | Solved | Attempts |\n|---|---|---|---|---|\n")
	for i, r := range rows {
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + playerLink(r.addr) + " | " + trialkit.Rank(r.solved) + " | " + strconv.Itoa(r.solved) + "/" + strconv.Itoa(len(trialkit.Trials)) + " | " + strconv.Itoa(r.tries) + " |\n")
	}
	return b.String()
}

func renderRecentTable(n int) string {
	if len(recent) == 0 {
		return "_No attempts yet._\n"
	}
	var b strings.Builder
	b.WriteString("| # | Block | Player | Trial | Result |\n|---|---|---|---|---|\n")
	count := 0
	for i := len(recent) - 1; i >= 0 && count < n; i-- {
		a := recent[i]
		res := "❌ fail"
		if a.Passed {
			res = "✅ pass"
		}
		b.WriteString("| " + strconv.Itoa(a.N) + " | " + strconv.FormatInt(a.Height, 10) + " | " + playerLink(a.Player.String()) + " | " + a.Trial + " | " + res + " |\n")
		count++
	}
	return b.String()
}

func renderRecent(n int) string {
	return "# Recent attempts\n\n" + renderRecentTable(n) + "\n[Back to the guild hall](" + home + ")\n"
}

// StarterRealm returns a complete realm file for trial t.
func StarterRealm(t trialkit.Trial) string {
	imports := "import \"" + pkgPath + "\""
	if strings.Contains(t.Starter, "strconv.") {
		imports = "import (\n\t\"strconv\"\n\n\t\"" + pkgPath + "\"\n)"
	}
	var call string
	switch t.ID {
	case "counter":
		call = "journeyman.SubmitCounter(cross(cur), Inc, Get)"
	case "ledger":
		call = "journeyman.SubmitLedger(cross(cur), Transfer, Balance)"
	default:
		fn := strings.TrimPrefix(strings.SplitN(t.Signature, "(", 2)[0], "func ")
		call = "journeyman." + t.Submit + "(cross(cur), " + fn + ")"
	}
	return "package mytrial\n\n" + imports + "\n\n" + t.Starter + "\n\n// Prove asks the guild to grade this realm. Call it after deploying.\nfunc Prove(cur realm) string {\n\treturn " + call + "\n}\n"
}

func renderTrial(id string) string {
	t, ok := trialkit.Find(id)
	if !ok {
		return "# Unknown trial\n\n[Back to the guild hall](" + home + ")\n"
	}
	var b strings.Builder
	b.WriteString("# Trial " + strconv.Itoa(t.Num) + ": " + t.Title + "\n\n")
	b.WriteString("_Teaches: " + t.Skill + "_\n\n")
	b.WriteString(t.Brief + "\n\n")
	b.WriteString("Your function:\n\n```go\n" + t.Signature + "\n```\n\n")
	b.WriteString("## Starter realm\n\nThis compiles, deploys and **fails** on purpose. Fix it, then deploy it under your own address.\n\n")
	b.WriteString("```go\n" + StarterRealm(t) + "```\n\n")
	b.WriteString("## Deploy and prove\n\n```sh\n")
	b.WriteString("gnokey maketx addpkg -pkgdir . -pkgpath gno.land/r/<your-address>/" + t.ID + "1 \\\n  -gas-fee 1000000ugnot -gas-wanted 20000000 -broadcast \\\n  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n\n")
	b.WriteString("gnokey maketx call -pkgpath gno.land/r/<your-address>/" + t.ID + "1 -func Prove \\\n  -gas-fee 1000000ugnot -gas-wanted 30000000 -broadcast \\\n  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n```\n\n")
	b.WriteString("Deployed code cannot be changed: to try again, fix it and deploy to a new path (`" + t.ID + "2`, `" + t.ID + "3`, ...). Every attempt is counted.\n\n")
	b.WriteString("## Solved by\n\n")
	list := solvers[t.ID]
	if len(list) == 0 {
		b.WriteString("_Nobody yet. The first solver is remembered forever._\n")
	} else {
		b.WriteString("Every solution is deployed code, so you can read it on chain (after you have tried yourself).\n\n| # | Player | Solution | Block | Attempts |\n|---|---|---|---|---|\n")
		for i, a := range list {
			s := players[a].Solved[t.ID]
			b.WriteString("| " + strconv.Itoa(i+1) + " | " + playerLink(a) + " | " + sourceLink(s.Realm) + " | " + strconv.FormatInt(s.Height, 10) + " | " + strconv.Itoa(s.Attempts) + " |\n")
		}
	}
	b.WriteString("\n[Back to the guild hall](" + home + ")\n")
	return b.String()
}

func renderPlayer(addr string) string {
	p, ok := players[addr]
	if !ok {
		return "# " + short(addr) + "\n\nThis address has not entered the guild yet.\n\n[Back to the guild hall](" + home + ")\n"
	}
	rank := trialkit.Rank(len(p.Solved))
	solved := make([]bool, len(trialkit.Trials))
	for i, t := range trialkit.Trials {
		_, solved[i] = p.Solved[t.ID]
	}
	var b strings.Builder
	b.WriteString("# " + rank + " " + short(addr) + "\n\n")
	b.WriteString(trialkit.BadgeImage(short(addr), rank, solved) + "\n\n")
	b.WriteString("Address: `" + addr + "` · joined at block " + strconv.FormatInt(p.Joined, 10) + " · " + strconv.Itoa(p.Attempts) + " attempts\n\n")
	if p.LastFail != "" {
		b.WriteString("> Last failure: " + p.LastFail + "\n\n")
	}
	b.WriteString("| # | Trial | Status | Solution | Attempts |\n|---|---|---|---|---|\n")
	for i, t := range trialkit.Trials {
		status, sol := "·", "—"
		if s, done := p.Solved[t.ID]; done {
			status = "✅"
			if s.First {
				status = "✅ 🥇 first"
			}
			sol = sourceLink(s.Realm)
		} else if p.Tries[t.ID] > 0 {
			status = "❌ not yet"
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | [" + t.Title + "](" + home + ":trial/" + t.ID + ") | " + status + " | " + sol + " | " + strconv.Itoa(p.Tries[t.ID]) + " |\n")
	}
	b.WriteString("\n[Back to the guild hall](" + home + ")\n")
	return b.String()
}
