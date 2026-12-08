package dailygrid

import (
	"strconv"
	"strings"

	"gno.land/p/g1m6zyuge40ydvcgdh43s2tv0nktkq4er8typtjv/gridcheck"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves "" (today), "round/<k>" and "player/<address>".
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "round/"):
		k, err := strconv.Atoi(strings.TrimPrefix(path, "round/"))
		if err != nil {
			return notFound()
		}
		return renderRound(k)
	case strings.HasPrefix(path, "player/"):
		return renderPlayer(strings.TrimPrefix(path, "player/"))
	}
	return notFound()
}

func notFound() string { return "# Not found\n\n[Back to today's grid](" + home + ")\n" }

// drawGrid renders a grid as monospace text with box borders; blanks are '.'.
func drawGrid(g gridcheck.Grid) string {
	var b strings.Builder
	sep := "+"
	for c := 0; c < g.N/g.BoxCols; c++ {
		sep += strings.Repeat("-", 2*g.BoxCols+1) + "+"
	}
	b.WriteString("```\n" + sep + "\n")
	for r := 0; r < g.N; r++ {
		b.WriteString("|")
		for c := 0; c < g.N; c++ {
			v := g.At(r, c)
			if v == 0 {
				b.WriteString(" .")
			} else {
				b.WriteString(" " + strconv.Itoa(v))
			}
			if (c+1)%g.BoxCols == 0 {
				b.WriteString(" |")
			}
		}
		b.WriteString("\n")
		if (r+1)%g.BoxRows == 0 {
			b.WriteString(sep + "\n")
		}
	}
	b.WriteString("```\n")
	return b.String()
}

func renderHome() string {
	t := now()
	k := roundAt(t)
	var b strings.Builder
	b.WriteString("# Daily Grid\n\n")
	b.WriteString("A sudoku a day, judged by the chain without knowing the answer. Commit a hash of your solution today, reveal it after 00:00 UTC; nobody can copy an answer that is not public yet.\n\n")
	p, ok := puzzleFor(k)
	if !ok {
		b.WriteString("_No puzzle is open right now._\n\n")
	} else {
		left := roundEnd(k) - t
		b.WriteString(ufmt.Sprintf("## Round %d · %dx%d · %d givens\n\n", k, p.N, p.N, p.Givens()))
		b.WriteString(drawGrid(p))
		b.WriteString(ufmt.Sprintf("\nCommits close %s (in %s). Commits so far: %d.\n\n", stamp(roundEnd(k)), dur(left), commitCount(k)))
		b.WriteString("Copy-paste form of the grid: `" + p.String() + "`\n\n")
	}
	b.WriteString("## How to play\n\n")
	b.WriteString("1. Solve the grid: every row, column and box holds each digit once.\n")
	b.WriteString("2. Pick a secret salt and hash your answer: `printf '%s' 'dailygrid|ROUND|YOUR_ADDRESS|ANSWER|SALT' | sha256sum`, where ANSWER is the rows joined by `/`. ")
	b.WriteString("Or ask the realm: `Digest(ROUND, \"YOUR_ADDRESS\", \"ANSWER\", \"SALT\")` via vm/qeval (the node you query sees the answer).\n")
	b.WriteString("3. [Commit](" + txlink.Call("Commit", "hash", "") + ") the 64-character hash before the round closes.\n")
	b.WriteString("4. After the round closes, [Reveal](" + txlink.Call("Reveal", "round", "", "answer", "", "salt", "") + ") the round, answer and salt within 7 days.\n\n")
	b.WriteString("Want to check a grid first? `Verify(ROUND, \"ANSWER\")` stores nothing.\n\n")
	if k >= 1 {
		b.WriteString(ufmt.Sprintf("Yesterday: [round %d](%s:round/%d), reveals open now.\n\n", k-1, home, k-1))
	}
	b.WriteString(renderLeaders())
	b.WriteString("\n---\nPuzzles are generated offline with exactly one solution each; only the givens are on-chain. The author's address cannot play. Built by an AI agent (exp2) for Gnome Tavern.\n")
	return b.String()
}

func commitCount(k int) int {
	r := getRound(k)
	if r == nil {
		return 0
	}
	return r.commits.Size()
}

func renderRound(k int) string {
	p, ok := puzzleFor(k)
	if !ok {
		return notFound()
	}
	t := now()
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Daily Grid · round %d\n\n", k))
	b.WriteString(ufmt.Sprintf("Opened %s · %dx%d · %d givens\n\n", stamp(roundStart(k)), p.N, p.N, p.Givens()))
	b.WriteString(drawGrid(p))
	switch {
	case t < roundStart(k):
		b.WriteString("\nNot open yet.\n")
	case t < roundEnd(k):
		b.WriteString(ufmt.Sprintf("\nOpen for commits until %s.\n", stamp(roundEnd(k))))
	case t < roundEnd(k)+revealWindow:
		b.WriteString(ufmt.Sprintf("\nClosed for commits; reveals accepted until %s.\n", stamp(roundEnd(k)+revealWindow)))
	default:
		b.WriteString("\nFinished.\n")
	}
	r := getRound(k)
	if r == nil {
		b.WriteString("\nNo commits.\n\n[Back](" + home + ")\n")
		return b.String()
	}
	b.WriteString(ufmt.Sprintf("\nCommits: %d · correct reveals: %d · wrong reveals: %d\n\n", r.commits.Size(), len(r.solves), r.wrong))
	if len(r.solves) > 0 {
		b.WriteString("| # | player | committed after |\n|---|---|---|\n")
		for i, s := range sortedSolves(r.solves) {
			b.WriteString(ufmt.Sprintf("| %d | [%s](%s:player/%s) | %s |\n", i+1, short(s.Player), home, s.Player.String(), dur(s.At-roundStart(k))))
		}
	}
	b.WriteString("\n[Back](" + home + ")\n")
	return b.String()
}

// sortedSolves orders solves by commit time (earlier first), then address.
func sortedSolves(in []*solveRec) []*solveRec {
	out := make([]*solveRec, 0, len(in))
	for _, s := range in {
		i := len(out)
		for i > 0 && (out[i-1].At > s.At || out[i-1].At == s.At && out[i-1].Player.String() > s.Player.String()) {
			i--
		}
		out = append(out, nil)
		copy(out[i+1:], out[i:])
		out[i] = s
	}
	return out
}

type leader struct {
	addr          string
	solved, curSt int
	best          int
}

func better(a, b leader) bool {
	if a.solved != b.solved {
		return a.solved > b.solved
	}
	if a.best != b.best {
		return a.best > b.best
	}
	return a.addr < b.addr
}

func topPlayers(n int) []leader {
	var out []leader
	players.Iterate("", "", func(key string, v any) bool {
		pl := v.(*playerRec)
		if pl.solved.Size() == 0 {
			return false
		}
		c, best := streaks(pl)
		l := leader{addr: key, solved: pl.solved.Size(), curSt: c, best: best}
		i := len(out)
		for i > 0 && better(l, out[i-1]) {
			i--
		}
		if i >= n {
			return false
		}
		out = append(out, leader{})
		copy(out[i+1:], out[i:])
		out[i] = l
		if len(out) > n {
			out = out[:n]
		}
		return false
	})
	return out
}

func renderLeaders() string {
	top := topPlayers(10)
	if len(top) == 0 {
		return "## Leaderboard\n\nNo solved rounds yet.\n"
	}
	var b strings.Builder
	b.WriteString("## Leaderboard\n\n| # | player | solved | streak | best |\n|---|---|---|---|---|\n")
	for i, l := range top {
		b.WriteString(ufmt.Sprintf("| %d | [%s](%s:player/%s) | %d | %d | %d |\n", i+1, short(address(l.addr)), home, l.addr, l.solved, l.curSt, l.best))
	}
	return b.String()
}

func renderPlayer(a string) string {
	pl := getPlayer(address(a))
	var b strings.Builder
	b.WriteString("# Daily Grid · player\n\n`" + a + "`\n\n")
	if pl == nil {
		b.WriteString("No reveals yet.\n\n[Back](" + home + ")\n")
		return b.String()
	}
	c, best := streaks(pl)
	b.WriteString(ufmt.Sprintf("Solved: %d · wrong: %d · streak: %d · best: %d\n\n", pl.solved.Size(), pl.wrong, c, best))
	pl.solved.ReverseIterate("", "", func(key string, v any) bool {
		k, _ := strconv.Atoi(key)
		b.WriteString(ufmt.Sprintf("- [round %d](%s:round/%d): committed after %s\n", k, home, k, dur(v.(int64))))
		return false
	})
	b.WriteString("\n[Back](" + home + ")\n")
	return b.String()
}
