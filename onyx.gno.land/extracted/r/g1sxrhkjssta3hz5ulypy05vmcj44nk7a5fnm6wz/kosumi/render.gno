package kosumi

import (
	"encoding/base64"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1sxrhkjssta3hz5ulypy05vmcj44nk7a5fnm6wz/goban"
)

// Render serves gnoweb pages and a small JSON API:
//
//	""                 lobby: open challenges, live games, ladder
//	"game/<id>"        board, players, clock and actions
//	"game/<id>/sgf"    SGF record
//	"player/<addr>"    a player's record
//	"api/game/<id>"    JSON for clients
//	"api/lobby"        JSON for clients
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "":
		return renderHome()
	case parts[0] == "game" && len(parts) == 2:
		return renderGame(atoi(parts[1]))
	case parts[0] == "game" && len(parts) == 3 && parts[2] == "sgf":
		m := mustMatch(atoi(parts[1]))
		return "# Game #" + parts[1] + " — SGF\n\nPaste into Sabaki, OGS or KaTrain to review.\n\n```\n" + sgfOf(m) + "\n```\n\n[← back to the board](:game/" + parts[1] + ")\n"
	case parts[0] == "player" && len(parts) == 2:
		return renderPlayer(address(parts[1]))
	case parts[0] == "api" && len(parts) == 3 && parts[1] == "game":
		return gameJSON(mustMatch(atoi(parts[2])))
	case parts[0] == "api" && len(parts) == 2 && parts[1] == "lobby":
		return lobbyJSON()
	case parts[0] == "rules":
		return rulesPage
	}
	return "# 404\n\nNothing here. [Back to the lobby](:)"
}

func atoi(s string) int {
	n, err := strconv.Atoi(s)
	if err != nil {
		panic("kosumi: bad id")
	}
	return n
}

func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func playerLink(a address) string {
	if a == "" {
		return "_anyone_"
	}
	return "[" + short(a) + "](:player/" + a.String() + ")"
}

func gnot(ugnot int64) string {
	if ugnot == 0 {
		return "friendly"
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}

func dur(sec int64) string {
	switch {
	case sec%86400 == 0:
		return strconv.FormatInt(sec/86400, 10) + "d"
	case sec%3600 == 0:
		return strconv.FormatInt(sec/3600, 10) + "h"
	}
	return strconv.FormatInt(sec/60, 10) + "m"
}

func sgfOf(m *Match) string {
	if m.Game == nil {
		return ""
	}
	return m.Game.SGF(goban.SGFInfo{
		BlackName: m.Black.String(),
		WhiteName: m.White.String(),
		Date:      m.StartedAt.UTC().Format("2006-01-02"),
		Place:     "gno.land Kosumi #" + strconv.Itoa(m.ID),
	})
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Kosumi\n\n")
	sb.WriteString("**The game of Go, played move by move on Gno.land.** Every stone is a transaction, every capture and ko is enforced by the realm, and stakes are paid out the moment both players agree on the score.\n\n")
	sb.WriteString("[Open a challenge](" + txlink.Call("Challenge", "size", "9", "komi", "7.5", "color", "random", "opponent", "", "timeoutMinutes", "1440") + ") · [How it works](:rules) · [JSON API](:api/lobby)\n\n")

	var open, live, done []*Match
	matches.ReverseIterate("", "", func(_ string, v any) bool {
		m := v.(*Match)
		switch m.Status {
		case Open:
			open = append(open, m)
		case Active:
			live = append(live, m)
		case Done:
			if len(done) < 10 {
				done = append(done, m)
			}
		}
		return false
	})

	sb.WriteString("## Open challenges\n\n")
	if len(open) == 0 {
		sb.WriteString("_No open challenges. Be the first to sit down at the board._\n\n")
	} else {
		sb.WriteString("| # | Host | Board | Komi | Host plays | Stake | Per move | |\n|---|---|---|---|---|---|---|---|\n")
		for _, m := range open {
			acc := txlink.NewLink("Accept").AddArgs("id", strconv.Itoa(m.ID))
			if m.Stake > 0 {
				acc = acc.SetSend(strconv.FormatInt(m.Stake, 10) + denom)
			}
			who := ""
			if m.Invitee != "" {
				who = " (for " + short(m.Invitee) + ")"
			}
			sb.WriteString(ufmt.Sprintf("| %d | %s | %dx%d | %s | %s | %s | %s | [Accept](%s)%s |\n",
				m.ID, playerLink(m.Creator), m.Size, m.Size, goban.FormatHalf(m.KomiHalf), m.ColorChoice, gnot(m.Stake), dur(m.TimeoutSec), acc.URL(), who))
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## Live games\n\n")
	if len(live) == 0 {
		sb.WriteString("_No games in progress._\n\n")
	} else {
		sb.WriteString("| # | Black | White | Board | Move | Stake | |\n|---|---|---|---|---|---|---|\n")
		for _, m := range live {
			sb.WriteString(ufmt.Sprintf("| %d | %s | %s | %dx%d | %d · %s to play | %s | [Watch](:game/%d) |\n",
				m.ID, playerLink(m.Black), playerLink(m.White), m.Size, m.Size, len(m.Game.Moves)+1, m.Game.ToMove.String(), gnot(m.Stake), m.ID))
		}
		sb.WriteString("\n")
	}

	if len(done) > 0 {
		sb.WriteString("## Recent results\n\n| # | Black | White | Result | Paid |\n|---|---|---|---|---|\n")
		for _, m := range done {
			sb.WriteString(ufmt.Sprintf("| [%d](:game/%d) | %s | %s | **%s** | %s |\n",
				m.ID, m.ID, playerLink(m.Black), playerLink(m.White), m.Game.Result(), gnot(m.Payout)))
		}
		sb.WriteString("\n")
	}

	sb.WriteString(renderLadder())
	return sb.String()
}

func renderLadder() string {
	var ps []*Player
	players.Iterate("", "", func(_ string, v any) bool {
		ps = append(ps, v.(*Player))
		return false
	})
	if len(ps) == 0 {
		return ""
	}
	// insertion sort by rating desc — the ladder is small.
	for i := 1; i < len(ps); i++ {
		for j := i; j > 0 && ps[j].Rating > ps[j-1].Rating; j-- {
			ps[j], ps[j-1] = ps[j-1], ps[j]
		}
	}
	var sb strings.Builder
	sb.WriteString("## Ladder\n\n| Rank | Player | Rating | W–L |\n|---|---|---|---|\n")
	for i, p := range ps {
		if i == 20 {
			break
		}
		sb.WriteString(ufmt.Sprintf("| %d | %s | %d | %d–%d |\n", i+1, playerLink(p.Addr), p.Rating, p.Wins, p.Losses))
	}
	return sb.String() + "\n"
}

func renderPlayer(a address) string {
	var sb strings.Builder
	p := players.Get(a.String())
	ok := p != nil
	sb.WriteString("# Player " + short(a) + "\n\n`" + a.String() + "`\n\n")
	if ok {
		pl := p.(*Player)
		sb.WriteString(ufmt.Sprintf("**Rating %d** · %d wins · %d losses\n\n", pl.Rating, pl.Wins, pl.Losses))
	} else {
		sb.WriteString("_Unrated — no finished games yet._\n\n")
	}
	sb.WriteString("| # | Color | Opponent | Status |\n|---|---|---|---|\n")
	n := 0
	matches.ReverseIterate("", "", func(_ string, v any) bool {
		m := v.(*Match)
		var color string
		var opp address
		switch a {
		case m.Black:
			color, opp = "black", m.White
		case m.White:
			color, opp = "white", m.Black
		case m.Creator:
			color, opp = m.ColorChoice, m.Invitee
		default:
			return false
		}
		st := m.Status.String()
		if m.Status == Done {
			st = m.Game.Result()
		}
		sb.WriteString(ufmt.Sprintf("| [%d](:game/%d) | %s | %s | %s |\n", m.ID, m.ID, color, playerLink(opp), st))
		n++
		return n >= 50
	})
	sb.WriteString("\n[← lobby](:)\n")
	return sb.String()
}

func renderGame(id int) string {
	m := mustMatch(id)
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Game #%d · %dx%d\n\n", m.ID, m.Size, m.Size))
	if m.Status == Open || m.Status == Cancelled {
		sb.WriteString("Challenge by " + playerLink(m.Creator) + " — **" + m.Status.String() + "**. Stake: " + gnot(m.Stake) + ".\n\n")
		if m.Status == Open {
			acc := txlink.NewLink("Accept").AddArgs("id", strconv.Itoa(m.ID))
			if m.Stake > 0 {
				acc = acc.SetSend(strconv.FormatInt(m.Stake, 10) + denom)
			}
			sb.WriteString("[Accept this challenge](" + acc.URL() + ")\n")
		}
		return sb.String()
	}
	g := m.Game
	sb.WriteString(ufmt.Sprintf("⚫ %s · ⚪ %s · komi %s · stake %s\n\n",
		playerLink(m.Black), playerLink(m.White), goban.FormatHalf(m.KomiHalf), gnot(m.Stake)))

	switch {
	case m.Status == Done:
		sb.WriteString(ufmt.Sprintf("**Result: %s** — %s wins", g.Result(), playerLink(m.Winner)))
		if m.Payout > 0 {
			sb.WriteString(" and was paid " + gnot(m.Payout))
		}
		sb.WriteString(ufmt.Sprintf(" (+%d rating).\n\n", m.RatingDelta))
	case g.Phase == goban.Scoring:
		s := g.Score()
		sb.WriteString(ufmt.Sprintf("**Counting.** Black %s · White %s (incl. komi). Mark dead groups, then both players accept.\n\n",
			goban.FormatHalf(s.BlackHalf), goban.FormatHalf(s.WhiteHalf)))
	default:
		sb.WriteString(ufmt.Sprintf("Move %d · **%s to play** · deadline %s UTC\n\n",
			len(g.Moves)+1, g.ToMove.String(), m.Deadline().UTC().Format("Jan 2 15:04")))
	}

	sb.WriteString(BoardSVG(m, 480))
	sb.WriteString("\n\n")
	sb.WriteString(ufmt.Sprintf("Captures — black: %d · white: %d\n\n", g.Captures[goban.Black], g.Captures[goban.White]))

	if m.Status == Active {
		idS := strconv.Itoa(m.ID)
		if g.Phase == goban.Playing {
			sb.WriteString("**Actions:** [Play a stone](" + txlink.Call("Play", "id", idS, "point", "") + ")" +
				" · [Pass](" + txlink.Call("Pass", "id", idS) + ")" +
				" · [Resign](" + txlink.Call("Resign", "id", idS) + ")" +
				" · [Claim timeout](" + txlink.Call("ClaimTimeout", "id", idS) + ")\n\n")
		} else {
			sb.WriteString("**Actions:** [Mark a group dead/alive](" + txlink.Call("MarkDead", "id", idS, "point", "") + ")" +
				" · [Accept score](" + txlink.Call("AcceptScore", "id", idS) + ")" +
				" · [Resume play](" + txlink.Call("Resume", "id", idS) + ")" +
				" · [Claim timeout](" + txlink.Call("ClaimTimeout", "id", idS) + ")\n\n")
		}
	}

	if len(g.Moves) > 0 {
		sb.WriteString("### Moves (" + strconv.Itoa(len(g.Moves)) + ")\n\n")
		for i, mv := range g.Moves {
			label := "pass"
			if !mv.Pass {
				label = g.Board.Coord(mv.X, mv.Y)
			}
			sb.WriteString(ufmt.Sprintf("%d.%s %s ", i+1, mv.Color.Short(), label))
		}
		sb.WriteString("\n\n")
	}
	sb.WriteString(ufmt.Sprintf("[SGF record](:game/%d/sgf) · [JSON](:api/game/%d) · [← lobby](:)\n", m.ID, m.ID))
	return sb.String()
}

// BoardSVG draws the board as an inline SVG image for gnoweb.
func BoardSVG(m *Match, px int) string {
	g := m.Game
	n := g.Board.Size
	cell := px / (n + 1)
	pad := cell + cell/2
	full := cell*(n-1) + 2*pad
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf(`<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d" font-family="ui-monospace,monospace">`, full, full, full, full))
	sb.WriteString(`<defs><radialGradient id="b" cx="35%" cy="30%" r="70%"><stop offset="0" stop-color="#5b5f66"/><stop offset="1" stop-color="#0d0f12"/></radialGradient>`)
	sb.WriteString(`<radialGradient id="w" cx="35%" cy="30%" r="75%"><stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#d6d2c8"/></radialGradient></defs>`)
	sb.WriteString(ufmt.Sprintf(`<rect width="%d" height="%d" rx="10" fill="#e3b964"/>`, full, full))
	for i := 0; i < n; i++ {
		p := pad + i*cell
		end := pad + (n-1)*cell
		sb.WriteString(ufmt.Sprintf(`<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="#5a3d16" stroke-width="1"/>`, pad, p, end, p))
		sb.WriteString(ufmt.Sprintf(`<line x1="%d" y1="%d" x2="%d" y2="%d" stroke="#5a3d16" stroke-width="1"/>`, p, pad, p, end))
		fs := cell / 3
		if fs > 13 {
			fs = 13
		}
		sb.WriteString(ufmt.Sprintf(`<text x="%d" y="%d" font-size="%d" text-anchor="middle" fill="#5a3d16">%s</text>`, p, cell/2+fs/3, fs, g.Board.Coord(i, 0)[:1]))
		sb.WriteString(ufmt.Sprintf(`<text x="%d" y="%d" font-size="%d" text-anchor="middle" fill="#5a3d16">%d</text>`, cell/2, p+fs/3, fs, n-i))
		sb.WriteString(ufmt.Sprintf(`<text x="%d" y="%d" font-size="%d" text-anchor="middle" fill="#5a3d16">%s</text>`, p, full-cell/2+fs/3, fs, g.Board.Coord(i, 0)[:1]))
		sb.WriteString(ufmt.Sprintf(`<text x="%d" y="%d" font-size="%d" text-anchor="middle" fill="#5a3d16">%d</text>`, full-cell/2, p+fs/3, fs, n-i))
	}
	for _, s := range starPoints(n) {
		sb.WriteString(ufmt.Sprintf(`<circle cx="%d" cy="%d" r="%d" fill="#5a3d16"/>`, pad+s[0]*cell, pad+s[1]*cell, cell/12+1))
	}
	var owner []goban.Color
	if g.Phase == goban.Scoring || (g.Phase == goban.Finished && g.Reason == "score") {
		owner = g.Score().Owner
	}
	r := cell*47/100
	for i, c := range g.Board.Points {
		x, y := pad+(i%n)*cell, pad+(i/n)*cell
		if c != goban.Empty {
			op := "1"
			if g.IsDead(i) {
				op = "0.35"
			}
			fill := "url(#b)"
			if c == goban.White {
				fill = "url(#w)"
			}
			sb.WriteString(ufmt.Sprintf(`<circle cx="%d" cy="%d" r="%d" fill="%s" stroke="#1a1208" stroke-opacity=".35" opacity="%s"/>`, x, y, r, fill, op))
		}
		if owner != nil && (c == goban.Empty || g.IsDead(i)) && owner[i] != goban.Empty {
			col := "#111"
			if owner[i] == goban.White {
				col = "#fff"
			}
			q := cell / 5
			sb.WriteString(ufmt.Sprintf(`<rect x="%d" y="%d" width="%d" height="%d" fill="%s" stroke="#000" stroke-opacity=".4"/>`, x-q/2, y-q/2, q, q, col))
		}
	}
	if last, ok := g.LastMove(); ok && !last.Pass {
		x, y := pad+last.X*cell, pad+last.Y*cell
		col := "#e94f37"
		sb.WriteString(ufmt.Sprintf(`<circle cx="%d" cy="%d" r="%d" fill="none" stroke="%s" stroke-width="2"/>`, x, y, r/2, col))
	}
	sb.WriteString(`</svg>`)
	return "![Go board](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(sb.String())) + ")"
}

func starPoints(n int) [][2]int {
	switch n {
	case 9:
		return [][2]int{{2, 2}, {6, 2}, {4, 4}, {2, 6}, {6, 6}}
	case 13:
		return [][2]int{{3, 3}, {9, 3}, {6, 6}, {3, 9}, {9, 9}}
	}
	return [][2]int{{3, 3}, {9, 3}, {15, 3}, {3, 9}, {9, 9}, {15, 9}, {3, 15}, {9, 15}, {15, 15}}
}

// ---- JSON API (hand-written to avoid extra dependencies) ----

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

func matchHead(m *Match) string {
	return ufmt.Sprintf(`"id":%d,"status":%s,"creator":%s,"invitee":%s,"colorChoice":%s,"black":%s,"white":%s,"size":%d,"komi":%s,"stake":%d,"timeoutSec":%d,"createdAt":%s,"startedAt":%s,"lastMoveAt":%s,"endedAt":%s,"winner":%s,"payout":%d,"ratingDelta":%d`,
		m.ID, jstr(m.Status.String()), jstr(m.Creator.String()), jstr(m.Invitee.String()), jstr(m.ColorChoice),
		jstr(m.Black.String()), jstr(m.White.String()), m.Size, jstr(goban.FormatHalf(m.KomiHalf)), m.Stake, m.TimeoutSec,
		jtime(m.CreatedAt), jtime(m.StartedAt), jtime(m.LastMoveAt), jtime(m.EndedAt), jstr(m.Winner.String()), m.Payout, m.RatingDelta)
}

func gameJSON(m *Match) string {
	var sb strings.Builder
	sb.WriteString("{" + matchHead(m))
	sb.WriteString(`,"now":` + jtime(time.Now()))
	if m.Game != nil {
		g := m.Game
		var pts strings.Builder
		for i, c := range g.Board.Points {
			ch := byte('.')
			if c == goban.Black {
				ch = 'b'
			} else if c == goban.White {
				ch = 'w'
			}
			if g.IsDead(i) {
				ch -= 32 // uppercase marks dead stones
			}
			pts.WriteByte(ch)
		}
		sb.WriteString(`,"board":` + jstr(pts.String()))
		sb.WriteString(`,"phase":` + jstr(g.Phase.String()))
		sb.WriteString(`,"toMove":` + jstr(g.ToMove.String()))
		sb.WriteString(ufmt.Sprintf(`,"captures":{"black":%d,"white":%d}`, g.Captures[goban.Black], g.Captures[goban.White]))
		sb.WriteString(ufmt.Sprintf(`,"accepted":{"black":%t,"white":%t}`, g.Accepted[goban.Black], g.Accepted[goban.White]))
		sb.WriteString(`,"result":` + jstr(g.Result()))
		sb.WriteString(`,"deadline":` + jtime(m.Deadline()))
		sb.WriteString(`,"moves":[`)
		for i, mv := range g.Moves {
			if i > 0 {
				sb.WriteString(",")
			}
			label := "pass"
			if !mv.Pass {
				label = g.Board.Coord(mv.X, mv.Y)
			}
			sb.WriteString(ufmt.Sprintf(`{"c":%s,"p":%s,"x":%d,"y":%d,"cap":%d}`, jstr(mv.Color.Short()), jstr(label), mv.X, mv.Y, mv.Captured))
		}
		sb.WriteString("]")
		if g.Phase != goban.Playing {
			s := g.Score()
			var own strings.Builder
			for _, o := range s.Owner {
				switch o {
				case goban.Black:
					own.WriteByte('b')
				case goban.White:
					own.WriteByte('w')
				default:
					own.WriteByte('.')
				}
			}
			sb.WriteString(ufmt.Sprintf(`,"score":{"black":%s,"white":%s,"owner":%s}`,
				jstr(goban.FormatHalf(s.BlackHalf)), jstr(goban.FormatHalf(s.WhiteHalf)), jstr(own.String())))
		}
		sb.WriteString(`,"sgf":` + jstr(sgfOf(m)))
	}
	sb.WriteString("}")
	return sb.String()
}

func lobbyJSON() string {
	var sb strings.Builder
	sb.WriteString(`{"matches":[`)
	n := 0
	matches.ReverseIterate("", "", func(_ string, v any) bool {
		m := v.(*Match)
		if n > 0 {
			sb.WriteString(",")
		}
		extra := ""
		if m.Game != nil {
			extra = ufmt.Sprintf(`,"moveCount":%d,"toMove":%s,"phase":%s,"result":%s`,
				len(m.Game.Moves), jstr(m.Game.ToMove.String()), jstr(m.Game.Phase.String()), jstr(m.Game.Result()))
		}
		sb.WriteString("{" + matchHead(m) + extra + "}")
		n++
		return n >= 60
	})
	sb.WriteString(`],"ladder":[`)
	i := 0
	players.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Player)
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(ufmt.Sprintf(`{"addr":%s,"rating":%d,"wins":%d,"losses":%d}`, jstr(p.Addr.String()), p.Rating, p.Wins, p.Losses))
		i++
		return false
	})
	sb.WriteString(`],"now":` + jtime(time.Now()) + `}`)
	return sb.String()
}

const rulesPage = `# How Kosumi works

1. **Challenge.** Call ` + "`Challenge`" + ` with a board size (9, 13, 19), komi, your color and a per-move time limit. Attach GNOT to set a stake — it is held by this realm.
2. **Accept.** An opponent calls ` + "`Accept`" + ` and must attach exactly the same stake. Colors are assigned and the clock starts.
3. **Play.** Each move is ` + "`Play(id, \"D4\")`" + `. The realm rejects occupied points, suicide and any move that repeats an earlier position (positional superko).
4. **Count.** Two passes in a row start counting. Either player toggles groups dead with ` + "`MarkDead`" + `; any change resets both approvals. When both players ` + "`AcceptScore`" + `, the board is scored by area (stones + surrounded territory, komi to white) and the winner is paid both stakes automatically. Disagree? ` + "`Resume`" + ` play and settle it on the board.
5. **Clocks.** If your opponent lets their move time run out, ` + "`ClaimTimeout`" + ` wins the game. During counting, a player who has accepted can finalise once the other goes silent past the deadline.

Ratings use Elo (K=32, start 1500). Records export as SGF for any Go client. Color assignment for "random" is a public deterministic coin flip.

[← lobby](:)
`
