package kiforahall

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1sxrhkjssta3hz5ulypy05vmcj44nk7a5fnm6wz/goban"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves gnoweb pages and a small JSON API for the web client:
//
//	""                lobby (markdown)
//	api/duels         open/active/recent duels
//	api/duel/<id>     one duel, same shape as Kifora's game API
//	api/hunt/<addr>   puzzles, daily number, leaderboard, and <addr>'s progress
func Render(path string) string {
	path = strip(path)
	switch {
	case path == "":
		return lobby()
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
	return "# Not found\n\n[Back to the hall](/r/g1sxrhkjssta3hz5ulypy05vmcj44nk7a5fnm6wz/kiforahall)"
}

func lobby() string {
	var sb strings.Builder
	sb.WriteString("# Kifora Hall\n\nQuick Go-family games, every move a transaction. Rules come from the shared `goban` package.\n\n")
	sb.WriteString("## Atari Duel\n\nFirst capture wins, on a 9×9 board. Open a duel with `OpenDuel()`, join one with `JoinDuel(id)`, play with `DuelMove(id, \"E5\")`.\n\n")
	sb.WriteString("| # | Black | White | Status | Moves |\n|---|---|---|---|---|\n")
	n := 0
	duels.ReverseIterate("", "", func(_ string, v any) bool {
		d := v.(*Duel)
		moves := 0
		if d.Game != nil {
			moves = len(d.Game.Moves)
		}
		sb.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %d |\n", d.ID, short(d.Black), short(d.White), d.Status, moves))
		n++
		return n >= 15
	})
	sb.WriteString(ufmt.Sprintf("\n## Daily Hunt\n\nToday's puzzle is **#%d · %s** — %s Submit with `Solve(%d, \"<point>\")`.\n", DailyPuzzle(), puzzles[DailyPuzzle()-1].Title, puzzles[DailyPuzzle()-1].Prompt, DailyPuzzle()))
	return sb.String()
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
