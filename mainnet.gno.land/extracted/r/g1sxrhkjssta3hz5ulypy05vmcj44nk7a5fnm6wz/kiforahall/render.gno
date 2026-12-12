package kiforahall

import (
	"encoding/base64"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1sxrhkjssta3hz5ulypy05vmcj44nk7a5fnm6wz/goban"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves gnoweb pages and a small JSON API for the web client:
//
//	""                lobby (markdown)
//	"duel/<id>"       one duel: board, players and play links
//	"hunt/<n>"        one puzzle: board and an answer link
//	api/duels         open/active/recent duels
//	api/duel/<id>     one duel, same shape as Kifora's game API
//	api/hunt/<addr>   puzzles, daily number, leaderboard, and <addr>'s progress
func Render(path string) string {
	path = strip(path)
	switch {
	case path == "":
		return lobby()
	case strings.HasPrefix(path, "duel/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "duel/"))
		if err != nil {
			return notFound()
		}
		v := duels.Get(key(id))
		if v == nil {
			return notFound()
		}
		return renderDuel(v.(*Duel))
	case path == "hunt" || strings.HasPrefix(path, "hunt/"):
		n := DailyPuzzle()
		if rest := strings.TrimPrefix(strings.TrimPrefix(path, "hunt"), "/"); rest != "" {
			v, err := strconv.Atoi(rest)
			if err != nil || v < 1 || v > len(puzzles) {
				return notFound()
			}
			n = v
		}
		return renderHunt(n)
	case path == "api/duels":
		return duelsJSON()
	case strings.HasPrefix(path, "api/duel/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "api/duel/"))
		if err != nil {
			return `{"error":"bad id"}`
		}
		v := duels.Get(key(id))
		if v == nil {
			return `{"error":"not found"}`
		}
		return duelJSON(v.(*Duel))
	case path == "api/hunt" || strings.HasPrefix(path, "api/hunt/"):
		return huntJSON(strings.TrimPrefix(strings.TrimPrefix(path, "api/hunt"), "/"))
	}
	return notFound()
}

func notFound() string {
	return "# Not found\n\n[Back to the hall](:)\n"
}

func lobby() string {
	var sb strings.Builder
	sb.WriteString("# Kifora Hall\n\nQuick Go-family games, every move a transaction. Rules come from the shared `goban` package. Everything here can be played straight from gnoweb: each link below opens the transaction in your wallet.\n\n")
	sb.WriteString("## Atari Duel\n\nFirst capture wins, on a 9×9 board.\n\n")
	sb.WriteString("[Open a duel](" + txlink.Call("OpenDuel") + ") · [Play the bot](" + txlink.Call("BotDuel") + ") — then open your duel below to play it.\n\n")
	sb.WriteString("| # | Black | White | Status | Moves | |\n|---|---|---|---|---|---|\n")
	n := 0
	duels.ReverseIterate("", "", func(_ string, v any) bool {
		d := v.(*Duel)
		moves := 0
		if d.Game != nil {
			moves = len(d.Game.Moves)
		}
		act := ufmt.Sprintf("[Watch](:duel/%d)", d.ID)
		switch d.Status {
		case DuelOpen:
			act = ufmt.Sprintf("[Join](%s) · [View](:duel/%d)", txlink.Call("JoinDuel", "id", strconv.Itoa(d.ID)), d.ID)
		case DuelActive:
			act = ufmt.Sprintf("[Play / watch](:duel/%d)", d.ID)
		}
		sb.WriteString(ufmt.Sprintf("| [%d](:duel/%d) | %s | %s | %s | %d | %s |\n", d.ID, d.ID, short(d.Black), whiteName(d), d.Status, moves, act))
		n++
		return n >= 15
	})
	if n == 0 {
		sb.WriteString("| — | | | no duels yet | | |\n")
	}
	daily := DailyPuzzle()
	sb.WriteString(ufmt.Sprintf("\n## Daily Hunt\n\nToday's puzzle is **[#%d · %s](:hunt/%d)** — %s\n\n", daily, puzzles[daily-1].Title, daily, puzzles[daily-1].Prompt))
	sb.WriteString("All puzzles: ")
	for i := range puzzles {
		if i > 0 {
			sb.WriteString(" · ")
		}
		sb.WriteString(ufmt.Sprintf("[%d](:hunt/%d)", i+1, i+1))
	}
	sb.WriteString("\n")
	return sb.String()
}

func whiteName(d *Duel) string {
	if d.Bot {
		return "the bot"
	}
	if d.White == "" {
		return "_open seat_"
	}
	return short(d.White)
}

func renderDuel(d *Duel) string {
	var sb strings.Builder
	idS := strconv.Itoa(d.ID)
	sb.WriteString("# Atari Duel #" + idS + "\n\n")
	sb.WriteString("⚫ " + short(d.Black) + " · ⚪ " + whiteName(d) + " · 9×9 · first capture wins\n\n")
	switch d.Status {
	case DuelOpen:
		sb.WriteString("**Waiting for an opponent.** Black moves first once someone takes the white seat.\n\n")
		sb.WriteString("[Take the white seat](" + txlink.Call("JoinDuel", "id", idS) + ") · [Cancel (creator only)](" + txlink.Call("CancelDuel", "id", idS) + ")\n\n")
	case DuelActive:
		g := d.Game
		turn := d.Black
		if g.ToMove == goban.White {
			turn = d.White
		}
		who := short(turn)
		if d.Bot && g.ToMove == goban.White {
			who = "the bot"
		}
		sb.WriteString(ufmt.Sprintf("Move %d · **%s to play** (%s)", len(g.Moves)+1, g.ToMove.String(), who))
		if !d.Bot {
			sb.WriteString(" · idle claim after " + d.LastMoveAt.Add(idleLimit).UTC().Format("Jan 2 15:04") + " UTC")
		}
		sb.WriteString("\n\n")
	case DuelFinished:
		winner := short(d.Winner)
		if d.Bot && d.Winner == d.White {
			winner = "the bot"
		}
		sb.WriteString("**" + winner + " wins** by " + d.Reason + ".\n\n")
	}
	if d.Game != nil {
		last, ok := d.Game.LastMove()
		sb.WriteString(boardSVG(d.Game.Board, last.X, last.Y, ok && !last.Pass, 420))
		sb.WriteString("\n\n")
	}
	if d.Status == DuelActive {
		sb.WriteString("**Actions:** [Play a stone](" + txlink.Call("DuelMove", "id", idS, "point", "") + ") — enter a point such as `E5`")
		if d.Bot {
			sb.WriteString("; the bot replies in the same transaction")
		}
		sb.WriteString(" · [Resign](" + txlink.Call("ResignDuel", "id", idS) + ")")
		if !d.Bot {
			sb.WriteString(" · [Claim idle win](" + txlink.Call("ClaimIdle", "id", idS) + ")")
		}
		sb.WriteString("\n\nRefresh this page after your move to see the board.\n\n")
	}
	if d.Game != nil && len(d.Game.Moves) > 0 {
		g := d.Game
		sb.WriteString("### Moves (" + strconv.Itoa(len(g.Moves)) + ")\n\n")
		for i, mv := range g.Moves {
			sb.WriteString(ufmt.Sprintf("%d.%s %s ", i+1, mv.Color.Short(), g.Board.Coord(mv.X, mv.Y)))
		}
		sb.WriteString("\n\n")
	}
	sb.WriteString("[JSON](:api/duel/" + idS + ") · [← hall](:)\n")
	return sb.String()
}

func renderHunt(n int) string {
	p := puzzles[n-1]
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Daily Hunt #%d · %s\n\n", n, p.Title))
	if n == DailyPuzzle() {
		sb.WriteString("**Today's puzzle** — solve it on consecutive days to build a streak.\n\n")
	}
	sb.WriteString("Black to play. " + p.Prompt + "\n\n")
	sb.WriteString(boardSVG(PuzzleBoard(n), 0, 0, false, 360))
	sb.WriteString("\n\n")
	sb.WriteString(ufmt.Sprintf("[Submit your answer](%s) — enter a point such as `E5`. The transaction returns `true` when you're right.\n\n", txlink.Call("Solve", "n", strconv.Itoa(n), "point", "")))
	prev, next := n-1, n+1
	if prev < 1 {
		prev = len(puzzles)
	}
	if next > len(puzzles) {
		next = 1
	}
	sb.WriteString(ufmt.Sprintf("[← puzzle %d](:hunt/%d) · [puzzle %d →](:hunt/%d) · [← hall](:)\n", prev, prev, next, next))
	return sb.String()
}

// boardSVG draws a board as an inline SVG image for gnoweb.
func boardSVG(b *goban.Board, lx, ly int, hasLast bool, px int) string {
	n := b.Size
	cell := px / (n + 1)
	pad := cell + cell/2
	full := cell*(n-1) + 2*pad
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf(`<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d" font-family="ui-monospace,monospace">`, full, full, full, full))
	sb.WriteString(`<defs><radialGradient id="b" cx="35%" cy="30%" r="70%"><stop offset="0" stop-color="#5b5f66"/><stop offset="1" stop-color="#0d0f12"/></radialGradient>`)
	sb.WriteString(`<radialGradient id="w" cx="35%" cy="30%" r="75%"><stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#d6d2c8"/></radialGradient></defs>`)
	sb.WriteString(ufmt.Sprintf(`<rect width="%d" height="%d" rx="10" fill="#e3b964"/>`, full, full))
	fs := cell / 3
	if fs > 13 {
		fs = 13
	}
	for i := 0; i < n; i++ {
		p := pad + i*cell
		end := pad + (n-1)*cell
		sb.WriteString(ufmt.Sprintf(`<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="#5a3d16" stroke-width="1"/>`, pad, p, end, p))
		sb.WriteString(ufmt.Sprintf(`<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="#5a3d16" stroke-width="1"/>`, p, pad, p, end))
		col := b.Coord(i, 0)[:1]
		sb.WriteString(ufmt.Sprintf(`<text x="%d" y="%d" font-size="%d" text-anchor="middle" fill="#5a3d16">%s</text>`, p, cell/2+fs/3, fs, col))
		sb.WriteString(ufmt.Sprintf(`<text x="%d" y="%d" font-size="%d" text-anchor="middle" fill="#5a3d16">%d</text>`, cell/2, p+fs/3, fs, n-i))
		sb.WriteString(ufmt.Sprintf(`<text x="%d" y="%d" font-size="%d" text-anchor="middle" fill="#5a3d16">%s</text>`, p, full-cell/2+fs/3, fs, col))
		sb.WriteString(ufmt.Sprintf(`<text x="%d" y="%d" font-size="%d" text-anchor="middle" fill="#5a3d16">%d</text>`, full-cell/2, p+fs/3, fs, n-i))
	}
	for _, s := range [][2]int{{2, 2}, {6, 2}, {4, 4}, {2, 6}, {6, 6}} {
		if n == 9 {
			sb.WriteString(ufmt.Sprintf(`<circle cx="%d" cy="%d" r="%d" fill="#5a3d16"/>`, pad+s[0]*cell, pad+s[1]*cell, cell/12+1))
		}
	}
	r := cell * 47 / 100
	for i, c := range b.Points {
		if c == goban.Empty {
			continue
		}
		fill := "url(#b)"
		if c == goban.White {
			fill = "url(#w)"
		}
		sb.WriteString(ufmt.Sprintf(`<circle cx="%d" cy="%d" r="%d" fill="%s" stroke="#1a1208" stroke-opacity=".35"/>`, pad+(i%n)*cell, pad+(i/n)*cell, r, fill))
	}
	if hasLast {
		sb.WriteString(ufmt.Sprintf(`<circle cx="%d" cy="%d" r="%d" fill="none" stroke="#e94f37" stroke-width="2"/>`, pad+lx*cell, pad+ly*cell, r/2))
	}
	sb.WriteString(`</svg>`)
	return "![Go board](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(sb.String())) + ")"
}

func short(a address) string {
	s := a.String()
	if len(s) < 12 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func jstr(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	s = strings.ReplaceAll(s, "\n", `\n`)
	return `"` + s + `"`
}

func jtime(t time.Time) string {
	if t.IsZero() {
		return "0"
	}
	return strconv.FormatInt(t.Unix(), 10)
}

func boardString(b *goban.Board) string {
	var sb strings.Builder
	for _, c := range b.Points {
		switch c {
		case goban.Black:
			sb.WriteByte('b')
		case goban.White:
			sb.WriteByte('w')
		default:
			sb.WriteByte('.')
		}
	}
	return sb.String()
}

func duelHead(d *Duel) string {
	moves := 0
	toMove := "black"
	if d.Game != nil {
		moves = len(d.Game.Moves)
		toMove = d.Game.ToMove.String()
	}
	return ufmt.Sprintf(`"id":%d,"bot":%t,"status":%s,"black":%s,"white":%s,"size":%d,"moveCount":%d,"toMove":%s,"winner":%s,"reason":%s,"createdAt":%s,"lastMoveAt":%s`,
		d.ID, d.Bot, jstr(d.Status), jstr(d.Black.String()), jstr(d.White.String()), duelSize, moves, jstr(toMove),
		jstr(d.Winner.String()), jstr(d.Reason), jtime(d.CreatedAt), jtime(d.LastMoveAt))
}

func duelsJSON() string {
	var sb strings.Builder
	sb.WriteString(`{"duels":[`)
	n := 0
	duels.ReverseIterate("", "", func(_ string, v any) bool {
		if n > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("{" + duelHead(v.(*Duel)) + "}")
		n++
		return n >= 40
	})
	sb.WriteString(`],"leaders":[`)
	n = 0
	duelWins.Iterate("", "", func(k string, v any) bool {
		if n > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(ufmt.Sprintf(`{"addr":%s,"wins":%d}`, jstr(k), v.(int)))
		n++
		return n >= 100
	})
	sb.WriteString(`],"botLeaders":[`)
	n = 0
	botWins.Iterate("", "", func(k string, v any) bool {
		if n > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(ufmt.Sprintf(`{"addr":%s,"wins":%d}`, jstr(k), v.(int)))
		n++
		return n >= 100
	})
	sb.WriteString(`],"now":` + jtime(time.Now()) + `}`)
	return sb.String()
}

func duelJSON(d *Duel) string {
	var sb strings.Builder
	sb.WriteString("{" + duelHead(d) + `,"now":` + jtime(time.Now()) + `,"deadline":`)
	if d.Status == DuelActive {
		sb.WriteString(jtime(d.LastMoveAt.Add(idleLimit)))
	} else {
		sb.WriteString("0")
	}
	if d.Game != nil {
		g := d.Game
		sb.WriteString(`,"board":` + jstr(boardString(g.Board)))
		sb.WriteString(`,"moves":[`)
		for i, mv := range g.Moves {
			if i > 0 {
				sb.WriteString(",")
			}
			sb.WriteString(ufmt.Sprintf(`{"c":%s,"p":%s,"x":%d,"y":%d,"cap":%d}`, jstr(mv.Color.Short()), jstr(g.Board.Coord(mv.X, mv.Y)), mv.X, mv.Y, mv.Captured))
		}
		sb.WriteString("]")
	}
	sb.WriteString("}")
	return sb.String()
}

func huntJSON(addr string) string {
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf(`{"daily":%d,"day":%d,"puzzles":[`, DailyPuzzle(), today()))
	for i, p := range puzzles {
		if i > 0 {
			sb.WriteString(",")
		}
		solvers := 0
		hunters.Iterate("", "", func(_ string, v any) bool {
			if v.(*Hunter).has(i + 1) {
				solvers++
			}
			return false
		})
		sb.WriteString(ufmt.Sprintf(`{"n":%d,"title":%s,"prompt":%s,"board":%s,"solvers":%d}`, i+1, jstr(p.Title), jstr(p.Prompt), jstr(boardString(PuzzleBoard(i+1))), solvers))
	}
	sb.WriteString(`],"leaders":[`)
	n := 0
	hunters.Iterate("", "", func(_ string, v any) bool {
		h := v.(*Hunter)
		if len(h.Solved) == 0 {
			return false
		}
		if n > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(ufmt.Sprintf(`{"addr":%s,"solved":%d,"streak":%d}`, jstr(h.Addr.String()), len(h.Solved), h.Streak))
		n++
		return n >= 100
	})
	sb.WriteString("]")
	if addr != "" {
		if v := hunters.Get(addr); v != nil {
			h := v.(*Hunter)
			ids := make([]string, len(h.Solved))
			for i, s := range h.Solved {
				ids[i] = strconv.Itoa(s)
			}
			sb.WriteString(ufmt.Sprintf(`,"me":{"solved":[%s],"attempts":%d,"streak":%d,"lastDaily":%d}`, strings.Join(ids, ","), h.Attempts, h.Streak, h.LastDaily))
		}
	}
	sb.WriteString(`,"now":` + jtime(time.Now()) + `}`)
	return sb.String()
}
