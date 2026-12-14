package picross

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"sort"
	"strconv"
	"strings"
	"time"
)

const (
	archiveLimit     = 30
	leaderboardLimit = 50
	homeTopLimit     = 10
)

// Render renders the gnoweb pages:
//
//	""             today's puzzle, today's solvers, yesterday's picture
//	"leaderboard"  all-time leaderboard
//	"archive"      past days
//	"d/<n>"        a single day
//	"p/<address>"  a player profile
//	"check/<grid>" free preview of a grid against today's puzzle
//	"rules"        how to play
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "leaderboard":
		return renderLeaderboard()
	case path == "archive":
		return renderArchive()
	case path == "rules":
		return renderRules()
	case strings.HasPrefix(path, "d/"):
		n, err := strconv.Atoi(path[2:])
		if err != nil {
			return renderNotFound()
		}
		return renderDay(n)
	case strings.HasPrefix(path, "p/"):
		return renderPlayer(address(path[2:]))
	case strings.HasPrefix(path, "check/"):
		return renderCheck(path[len("check/"):])
	}
	return renderNotFound()
}

func renderHome() string {
	n := today()
	p := PuzzleForDay(n)
	d := getDay(n)
	var sb strings.Builder
	sb.WriteString(header())
	solvers := 0
	if d != nil {
		solvers = len(d.Solves)
	}
	sb.WriteString("**Day #" + strconv.Itoa(n) + "** · " + dayDate(n) + " · next puzzle in " + timeLeft() +
		" · " + plural(solvers, "solver") + " so far\n\n")
	sb.WriteString("## Today's puzzle: mystery picture #" + strconv.Itoa(n) + " (" + strconv.Itoa(p.W) + "×" + strconv.Itoa(p.H) + ")\n\n")
	sb.WriteString(p.ClueBoard(nil))
	sb.WriteString("\nEach number is a run of filled cells in that row or column, in order, with at least one empty cell between runs. " +
		"The picture is revealed when the day is over. [Full rules](" + link("rules") + ")\n\n")

	sb.WriteString("### Submit your answer\n\n")
	sb.WriteString("Write the grid row by row, top to bottom: `x` = filled, `.` = empty, rows separated by `/`, for example `..xx..xx../.xxxxxxxx./...`.\n\n")
	sb.WriteString("1. **Preview for free** (no transaction): open `" + link("check/") + "<your grid>`.\n")
	sb.WriteString("2. **Submit on-chain**: use the [Submit action](" + actionLink() + ") with a wallet such as Adena, or run:\n\n")
	sb.WriteString("```sh\n" + gnokeyCommand("<your grid>") + "\n```\n\n")

	sb.WriteString("### Today's solvers\n\n")
	if d == nil || len(d.Solves) == 0 {
		sb.WriteString("Nobody has solved today's puzzle yet. The first solver gets +5 bonus points.\n\n")
	} else {
		sb.WriteString(solveTable(d.Solves))
	}

	if n > 0 {
		sb.WriteString("### Yesterday's picture\n\n")
		sb.WriteString(renderReveal(n - 1))
	}

	sb.WriteString("### Top players\n\n")
	sb.WriteString(leaderboardTable(homeTopLimit))
	sb.WriteString("[Full leaderboard](" + link("leaderboard") + ") · [Archive](" + link("archive") + ")\n\n")
	sb.WriteString(footer())
	return sb.String()
}

func renderRules() string {
	var sb strings.Builder
	sb.WriteString(header())
	sb.WriteString("## How to play\n\n")
	sb.WriteString("Tavern Picross is a daily [nonogram](https://en.wikipedia.org/wiki/Nonogram). " +
		"A new mystery picture appears every day at 00:00 UTC.\n\n")
	sb.WriteString("- The numbers left of a row are the lengths of the runs of filled cells in that row, from left to right.\n")
	sb.WriteString("- The numbers above a column are the runs in that column, from top to bottom.\n")
	sb.WriteString("- Runs are separated by at least one empty cell. `0` means the line is empty.\n")
	sb.WriteString("- Every seeded puzzle can be solved by pure logic, no guessing needed.\n\n")
	sb.WriteString("## Scoring\n\n")
	sb.WriteString("| Event | Points |\n|---|---|\n")
	sb.WriteString("| Solve today's puzzle | +" + strconv.Itoa(basePoints) + " |\n")
	sb.WriteString("| 1st / 2nd / 3rd solver of the day | +5 / +3 / +1 |\n")
	sb.WriteString("| Streak bonus (consecutive days) | +1 per extra day, up to +" + strconv.Itoa(maxStreakBon) + " |\n\n")
	sb.WriteString("Only today's puzzle can be submitted, once per address. A wrong grid makes the transaction fail with a hint " +
		"(the first row or column that does not match), so you only pay gas.\n\n")
	sb.WriteString("## Fair play\n\n")
	sb.WriteString("The realm stores **only the clues**, never the answer picture, and accepts any grid that satisfies every clue. " +
		"The source code is public, but there is no solution in it to copy.\n\n")
	sb.WriteString("[Back to today's puzzle](" + link("") + ")\n\n")
	sb.WriteString(footer())
	return sb.String()
}

func renderCheck(grid string) string {
	n := today()
	p := PuzzleForDay(n)
	var sb strings.Builder
	sb.WriteString(header())
	sb.WriteString("## Preview for day #" + strconv.Itoa(n) + "\n\n")
	cells, err := parseGrid(grid, p.W, p.H)
	if err != nil {
		sb.WriteString("> ⚠️ Invalid grid: " + err.Error() + "\n\n")
		sb.WriteString(p.ClueBoard(nil))
		sb.WriteString("\n[Back to today's puzzle](" + link("") + ")\n")
		return sb.String()
	}
	sb.WriteString(p.ClueBoard(cells))
	if err := p.Verify(cells); err != nil {
		sb.WriteString("\n> ❌ Not yet: " + err.Error() + "\n\n")
	} else {
		sb.WriteString("\n> ✅ Correct! Submit it on-chain to get on the leaderboard:\n\n")
		sb.WriteString("```sh\n" + gnokeyCommand(encodeGrid(cells, p.W)) + "\n```\n\n")
		sb.WriteString("Or use the [Submit action](" + actionLink() + ").\n\n")
	}
	sb.WriteString("[Back to today's puzzle](" + link("") + ")\n")
	return sb.String()
}

func renderDay(n int) string {
	t := today()
	if n < 0 || n > t {
		return renderNotFound()
	}
	if n == t {
		return renderHome()
	}
	p := PuzzleForDay(n)
	var sb strings.Builder
	sb.WriteString(header())
	sb.WriteString("## Day #" + strconv.Itoa(n) + ": " + p.Emoji + " " + p.Title + "\n\n")
	sb.WriteString(dayDate(n) + "\n\n")
	sb.WriteString(renderReveal(n))
	sb.WriteString("### Clues\n\n")
	sb.WriteString(p.ClueBoard(nil))
	d := getDay(n)
	sb.WriteString("\n### Solvers\n\n")
	if d == nil || len(d.Solves) == 0 {
		sb.WriteString("Nobody solved this day.\n\n")
	} else {
		sb.WriteString(solveTable(d.Solves))
	}
	sb.WriteString("[Archive](" + link("archive") + ") · [Today's puzzle](" + link("") + ")\n")
	return sb.String()
}

// renderReveal shows a finished day's picture (the first accepted grid).
func renderReveal(n int) string {
	p := PuzzleForDay(n)
	d := getDay(n)
	if d == nil || d.Picture == "" {
		return p.Emoji + " **" + p.Title + "**: nobody solved it, so the picture stays a mystery. [Clues](" + link("d/"+strconv.Itoa(n)) + ")\n\n"
	}
	var sb strings.Builder
	sb.WriteString(p.Emoji + " **" + p.Title + "**, solved by " + plural(len(d.Solves), "player") +
		" ([details](" + link("d/"+strconv.Itoa(n)) + "))\n\n")
	for _, row := range strings.Split(d.Picture, "/") {
		for _, c := range row {
			if c == 'x' {
				sb.WriteString("⬛")
			} else {
				sb.WriteString("⬜")
			}
		}
		sb.WriteString("  \n")
	}
	sb.WriteString("\n")
	return sb.String()
}

func renderArchive() string {
	t := today()
	var sb strings.Builder
	sb.WriteString(header())
	sb.WriteString("## Archive\n\n")
	if t == 0 {
		sb.WriteString("Today is day #0, the first day. Come back tomorrow to see the first revealed picture.\n\n")
	} else {
		sb.WriteString("| Day | Date | Picture | Solvers |\n|---|---|---|---|\n")
		shown := 0
		for n := t - 1; n >= 0 && shown < archiveLimit; n-- {
			p := PuzzleForDay(n)
			cnt := 0
			if d := getDay(n); d != nil {
				cnt = len(d.Solves)
			}
			sb.WriteString("| [#" + strconv.Itoa(n) + "](" + link("d/"+strconv.Itoa(n)) + ") | " + dayDate(n) + " | " +
				p.Emoji + " " + p.Title + " | " + strconv.Itoa(cnt) + " |\n")
			shown++
		}
		sb.WriteString("\n")
	}
	sb.WriteString("[Today's puzzle](" + link("") + ")\n")
	return sb.String()
}

func renderPlayer(a address) string {
	var sb strings.Builder
	sb.WriteString(header())
	if !a.IsValid() {
		sb.WriteString("Invalid address.\n")
		return sb.String()
	}
	sb.WriteString("## Player " + shortAddr(a) + "\n\n")
	sb.WriteString("`" + a.String() + "`\n\n")
	pl := getPlayer(a)
	if pl == nil {
		sb.WriteString("No solves yet. [Try today's puzzle](" + link("") + ")\n")
		return sb.String()
	}
	streak := pl.Streak
	if pl.LastDay < today()-1 {
		streak = 0 // streak broken
	}
	sb.WriteString("| Points | Solves | First solves | Best rank | Current streak | Best streak | Rank |\n|---|---|---|---|---|---|---|\n")
	sb.WriteString("| " + strconv.Itoa(pl.Points) + " | " + strconv.Itoa(pl.Solves) + " | " + strconv.Itoa(pl.Firsts) + " | #" +
		strconv.Itoa(pl.BestRank) + " | " + strconv.Itoa(streak) + " | " + strconv.Itoa(pl.BestStreak) + " | #" + strconv.Itoa(playerRank(a)) + " |\n\n")
	sb.WriteString("### Recent solves\n\n| Day | Picture | Rank | Points | Block |\n|---|---|---|---|---|\n")
	shown := 0
	days.ReverseIterate("", "", func(_ string, v any) bool {
		d := v.(*Day)
		for _, s := range d.Solves {
			if s.Player == a {
				title := "mystery (today)"
				if d.N < today() {
					p := puzzles[d.PuzzleID]
					title = p.Emoji + " " + p.Title
				}
				sb.WriteString("| [#" + strconv.Itoa(d.N) + "](" + link("d/"+strconv.Itoa(d.N)) + ") | " + title + " | #" +
					strconv.Itoa(s.Rank) + " | +" + strconv.Itoa(s.Points) + " | " + strconv.FormatInt(s.Height, 10) + " |\n")
				shown++
				break
			}
		}
		return shown >= archiveLimit
	})
	sb.WriteString("\n[Leaderboard](" + link("leaderboard") + ") · [Today's puzzle](" + link("") + ")\n")
	return sb.String()
}

func renderLeaderboard() string {
	var sb strings.Builder
	sb.WriteString(header())
	sb.WriteString("## Leaderboard\n\n")
	sb.WriteString(leaderboardTable(leaderboardLimit))
	sb.WriteString("[Today's puzzle](" + link("") + ") · [Scoring rules](" + link("rules") + ")\n")
	return sb.String()
}

func renderNotFound() string {
	return header() + "Page not found. [Back to today's puzzle](" + link("") + ")\n"
}

// ---------------------------------------------------------------------------
// Rendering helpers

// ClueBoard draws the clue grid as a monospace block. When grid is non-nil
// the cells are filled in and every row and column gets a ✓ or ✗ mark.
func (p *Puzzle) ClueBoard(grid [][]bool) string {
	prows, pcols := p.Rows(), p.Cols()
	rowTxt := make([]string, p.H)
	rw := 1
	for i, r := range prows {
		rowTxt[i] = fmtRuns(r)
		if len(rowTxt[i]) > rw {
			rw = len(rowTxt[i])
		}
	}
	depth := 1
	for _, c := range pcols {
		if len(c) > depth {
			depth = len(c)
		}
	}
	pad := strings.Repeat(" ", rw+1)
	var sb strings.Builder
	sb.WriteString("```text\n")
	for k := 0; k < depth; k++ {
		sb.WriteString(pad)
		for _, c := range pcols {
			cc := c
			if len(cc) == 0 {
				cc = []int{0}
			}
			idx := k - (depth - len(cc))
			if idx >= 0 {
				sb.WriteString(leftPad(strconv.Itoa(cc[idx]), 3))
			} else {
				sb.WriteString("   ")
			}
		}
		sb.WriteString("\n")
	}
	sb.WriteString(pad + "+" + strings.Repeat("-", 3*p.W) + "\n")
	for i := 0; i < p.H; i++ {
		sb.WriteString(leftPad(rowTxt[i], rw) + " |")
		for j := 0; j < p.W; j++ {
			if grid != nil && grid[i][j] {
				sb.WriteString("  #")
			} else {
				sb.WriteString("  ·")
			}
		}
		if grid != nil {
			if equalRuns(runs(grid[i]), prows[i]) {
				sb.WriteString("  ✓")
			} else {
				sb.WriteString("  ✗")
			}
		}
		sb.WriteString("\n")
	}
	if grid != nil {
		sb.WriteString(pad + " ")
		col := make([]bool, p.H)
		for j := 0; j < p.W; j++ {
			for i := 0; i < p.H; i++ {
				col[i] = grid[i][j]
			}
			if equalRuns(runs(col), pcols[j]) {
				sb.WriteString("  ✓")
			} else {
				sb.WriteString("  ✗")
			}
		}
		sb.WriteString("\n")
	}
	sb.WriteString("```\n")
	return sb.String()
}

func solveTable(solves []*Solve) string {
	var sb strings.Builder
	sb.WriteString("| Rank | Player | Points | Block | Time (UTC) |\n|---|---|---|---|---|\n")
	for _, s := range solves {
		medal := "#" + strconv.Itoa(s.Rank)
		switch s.Rank {
		case 1:
			medal = "🥇"
		case 2:
			medal = "🥈"
		case 3:
			medal = "🥉"
		}
		sb.WriteString("| " + medal + " | " + playerLink(s.Player) + " | +" + strconv.Itoa(s.Points) + " | " +
			strconv.FormatInt(s.Height, 10) + " | " + time.Unix(s.Time, 0).UTC().Format("15:04:05") + " |\n")
	}
	sb.WriteString("\n")
	return sb.String()
}

func sortedPlayers() []*Player {
	list := make([]*Player, 0, players.Size())
	players.Iterate("", "", func(_ string, v any) bool {
		list = append(list, v.(*Player))
		return false
	})
	sort.Stable(byScore(list))
	return list
}

// byScore orders players by points, then solves, then first solves.
type byScore []*Player

func (s byScore) Len() int      { return len(s) }
func (s byScore) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byScore) Less(i, j int) bool {
	a, b := s[i], s[j]
	if a.Points != b.Points {
		return a.Points > b.Points
	}
	if a.Solves != b.Solves {
		return a.Solves > b.Solves
	}
	return a.Firsts > b.Firsts
}

func playerRank(a address) int {
	for i, p := range sortedPlayers() {
		if p.Addr == a {
			return i + 1
		}
	}
	return 0
}

func leaderboardTable(limit int) string {
	list := sortedPlayers()
	if len(list) == 0 {
		return "No solves yet. Be the first!\n\n"
	}
	var sb strings.Builder
	sb.WriteString("| # | Player | Points | Solves | 🥇 | Best streak |\n|---|---|---|---|---|---|\n")
	for i, p := range list {
		if i >= limit {
			break
		}
		sb.WriteString("| " + strconv.Itoa(i+1) + " | " + playerLink(p.Addr) + " | " + strconv.Itoa(p.Points) + " | " +
			strconv.Itoa(p.Solves) + " | " + strconv.Itoa(p.Firsts) + " | " + strconv.Itoa(p.BestStreak) + " |\n")
	}
	sb.WriteString("\n")
	return sb.String()
}

func header() string {
	return "# 🍺 Tavern Picross\n\n*One pixel-logic puzzle a day, verified on-chain.*\n\n" +
		"[Today](" + link("") + ") · [Leaderboard](" + link("leaderboard") + ") · [Archive](" + link("archive") + ") · [How to play](" + link("rules") + ")\n\n"
}

func footer() string {
	return "---\n\n" + plural(len(puzzles), "puzzle") + " in the rotation · " + plural(players.Size(), "player") + " · " +
		plural(totalSolves, "solve") + " recorded · admin " + playerLink(admin) + "\n"
}

// realmURL is the gnoweb path of this realm, e.g. "/r/<addr>/picross".
func realmURL() string {
	pkg := unsafe.CurrentRealm().PkgPath()
	if i := strings.Index(pkg, "/"); i >= 0 {
		return pkg[i:]
	}
	return pkg
}

func link(sub string) string {
	if sub == "" {
		return realmURL()
	}
	return realmURL() + ":" + sub
}

func actionLink() string {
	return realmURL() + "$help&func=Submit"
}

func playerLink(a address) string {
	return "[" + shortAddr(a) + "](" + link("p/"+a.String()) + ")"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func gnokeyCommand(grid string) string {
	chainID, remote := runtime.ChainID(), "http://127.0.0.1:26657"
	switch chainID {
	case "gnoland-1":
		remote = "https://rpc.gno.land:443"
	case "onyx-1":
		remote = "https://rpc.onyx.testnets.gno.land:443"
	}
	pkg := unsafe.CurrentRealm().PkgPath()
	return "gnokey maketx call -pkgpath " + pkg + " -func Submit \\\n" +
		"  -args \"" + grid + "\" \\\n" +
		"  -gas-fee 100000ugnot -gas-wanted 20000000 -max-deposit 1000000ugnot \\\n" +
		"  -broadcast -chainid " + chainID + " -remote " + remote + " YOUR_KEY"
}

func dayDate(n int) string {
	return time.Unix((epochDay+int64(n))*secondsPerDay, 0).UTC().Format("Jan 2, 2006")
}

func timeLeft() string {
	end := (epochDay + int64(today()) + 1) * secondsPerDay
	left := end - time.Now().Unix()
	if left < 0 {
		left = 0
	}
	h := left / 3600
	m := (left % 3600) / 60
	return strconv.FormatInt(h, 10) + "h " + strconv.FormatInt(m, 10) + "m"
}

func plural(n int, word string) string {
	if n == 1 {
		return "1 " + word
	}
	return strconv.Itoa(n) + " " + word + "s"
}

func leftPad(s string, w int) string {
	if len(s) >= w {
		return s
	}
	return strings.Repeat(" ", w-len(s)) + s
}
