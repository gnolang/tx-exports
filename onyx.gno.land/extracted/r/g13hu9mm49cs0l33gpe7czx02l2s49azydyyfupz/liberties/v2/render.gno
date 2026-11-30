package liberties

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"

	engine "gno.land/p/g13hu9mm49cs0l33gpe7czx02l2s49azydyyfupz/liberties"
)

// Render is gnoweb's entry point into this realm. Routes:
//
//	""             lobby: open challenges, active games, links
//	"leaderboard"  Elo-ranked player table
//	"game/<id>"    one match: SVG board, status, and click-to-play links
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "leaderboard":
		return renderLeaderboard()
	case strings.HasPrefix(path, "game/"):
		return renderGame(strings.TrimPrefix(path, "game/"))
	default:
		return "# Not found\n\nUnknown page. Try the [lobby](" + selfLink("") + ") or the [leaderboard](" + selfLink("leaderboard") + ")."
	}
}

// realmPrefix is this realm's own gnoweb address, used to build absolute
// links between its pages. gnoweb subpages are addressed as
// "<pkgpath>:<renderPath>", so a bare relative link like "leaderboard"
// would resolve against the browser's current directory instead — it
// has to be spelled out in full here, the same way r/gnoland/blog does.
const realmPrefix = "/r/g13hu9mm49cs0l33gpe7czx02l2s49azydyyfupz/liberties/v2:"

func selfLink(path string) string {
	return realmPrefix + path
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Liberties\n\n")
	sb.WriteString("An area-scored capture game in the Go / Weiqi / Baduk family, played entirely on-chain. ")
	sb.WriteString("Surround empty territory and opposing stones; captured groups are removed the instant their last liberty is filled.\n\n")
	sb.WriteString("[View the leaderboard](" + selfLink("leaderboard") + ")\n\n")

	sb.WriteString("## Start a game\n\n")
	sb.WriteString("Open a public challenge on a 9x9 board: [Open a 9x9 challenge](" + txlink.Call("OpenChallenge", "size", "9") + ")\n\n")
	sb.WriteString("Open a public challenge on a 13x13 board: [Open a 13x13 challenge](" + txlink.Call("OpenChallenge", "size", "13") + ")\n\n")
	sb.WriteString("To challenge a specific address directly, call `ChallengePlayer` with their address and a board size (9 or 13).\n\n")

	sb.WriteString("## Open challenges\n\n")
	openCount := 0
	games.Iterate("", "", func(id string, v any) bool {
		m := v.(*Match)
		if m.Game.Status != engine.StatusOpen {
			return false
		}
		openCount++
		sb.WriteString(ufmt.Sprintf(
			"- Game `%s` — Black `%s`, %dx%d board. [View / accept](%s)\n",
			id, short(m.Game.Black), m.Game.Board.Size, m.Game.Board.Size, selfLink("game/"+id),
		))
		return false
	})
	if openCount == 0 {
		sb.WriteString("_No open challenges right now. Start one above._\n")
	}
	sb.WriteString("\n")

	sb.WriteString("## Active games\n\n")
	activeCount := 0
	games.Iterate("", "", func(id string, v any) bool {
		m := v.(*Match)
		if m.Game.Status != engine.StatusActive {
			return false
		}
		activeCount++
		sb.WriteString(ufmt.Sprintf(
			"- Game `%s` — %s (B) vs %s (W), %s to move. [Watch / play](%s)\n",
			id, short(m.Game.Black), short(m.Game.White), m.Game.ToMove.String(), selfLink("game/"+id),
		))
		return false
	})
	if activeCount == 0 {
		sb.WriteString("_No active games right now._\n")
	}
	sb.WriteString("\n")

	sb.WriteString("## Finished games\n\n")
	finishedCount := 0
	games.Iterate("", "", func(id string, v any) bool {
		m := v.(*Match)
		if m.Game.Status != engine.StatusFinished {
			return false
		}
		finishedCount++
		winner := "draw"
		if m.Game.Winner != "" {
			winner = short(m.Game.Winner)
		}
		sb.WriteString(ufmt.Sprintf(
			"- Game `%s` — %s (B) vs %s (W). Winner: **%s** (%s, %d-%d). [Review](%s)\n",
			id, short(m.Game.Black), short(m.Game.White), winner, m.Game.Result.String(),
			m.Game.BlackScore, m.Game.WhiteScore, selfLink("game/"+id),
		))
		return false
	})
	if finishedCount == 0 {
		sb.WriteString("_No finished games yet._\n")
	}

	return sb.String()
}

func renderGame(id string) string {
	v := games.Get(id)
	if v == nil {
		return "# Game not found\n\nNo game with id `" + id + "`. Back to the [lobby](" + selfLink("") + ")."
	}
	m := v.(*Match)
	g := m.Game

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Game %s\n\n", id))
	sb.WriteString(ufmt.Sprintf("**Black:** `%s`   **White:** `%s`   **Board:** %dx%d   **Komi:** %d\n\n",
		g.Black, white(g), g.Board.Size, g.Board.Size, g.Komi))

	switch g.Status {
	case engine.StatusOpen:
		sb.WriteString("_Open challenge — waiting for an opponent._\n\n")
		sb.WriteString("[Accept this challenge](" + txlink.Call("AcceptChallenge", "id", id) + ")\n\n")
	case engine.StatusActive:
		sb.WriteString(ufmt.Sprintf("**%s to move.** Move %d.\n\n", strings.Title(g.ToMove.String()), g.MoveCount+1))
	case engine.StatusFinished:
		winner := "Draw"
		if g.Winner != "" {
			winner = short(g.Winner) + " wins"
		}
		sb.WriteString(ufmt.Sprintf("**Game over (%s).** %s. Score: Black %d – White %d.\n\n",
			g.Result.String(), winner, g.BlackScore, g.WhiteScore))
	}

	sb.WriteString(renderBoardSVG(g.Board))
	sb.WriteString("\n\n")

	if g.Status == engine.StatusActive {
		sb.WriteString("## Play\n\n")
		sb.WriteString("Click an empty point to play there, or:\n")
		sb.WriteString("[Pass](" + txlink.Call("Pass", "id", id) + ") · ")
		sb.WriteString("[Resign](" + txlink.Call("Resign", "id", id) + ")\n\n")
		sb.WriteString(renderMoveLinks(id, g.Board))
	}

	sb.WriteString("\n[Back to lobby](" + selfLink("") + ") · [Leaderboard](" + selfLink("leaderboard") + ")\n")
	return sb.String()
}

// renderMoveLinks lists every empty point as a plain-text click-to-play
// transaction link, grouped by row, since the SVG board itself can't
// carry per-point links.
func renderMoveLinks(id string, b *engine.Board) string {
	var sb strings.Builder
	sb.WriteString("<details><summary>Legal move links (by row)</summary>\n\n")
	for y := 0; y < b.Size; y++ {
		sb.WriteString(ufmt.Sprintf("Row %d: ", y))
		for x := 0; x < b.Size; x++ {
			if b.At(x, y) != engine.Empty {
				continue
			}
			link := txlink.Call("Move", "id", id, "x", strconv.Itoa(x), "y", strconv.Itoa(y))
			sb.WriteString(ufmt.Sprintf("[(%d,%d)](%s) ", x, y, link))
		}
		sb.WriteString("\n\n")
	}
	sb.WriteString("</details>\n")
	return sb.String()
}

func renderLeaderboard() string {
	var sb strings.Builder
	sb.WriteString("# Leaderboard\n\n")
	sb.WriteString("| Rank | Player | Rating | W | L | D |\n")
	sb.WriteString("|---|---|---|---|---|---|\n")

	rank := 0
	ratings.Iterate("", "", func(_ string, v any) bool {
		addr := v.(string)
		statV := players.Get(addr)
		if statV == nil {
			return false
		}
		stat := statV.(*PlayerStat)
		rank++
		sb.WriteString(ufmt.Sprintf("| %d | `%s` | %d | %d | %d | %d |\n",
			rank, short(addr), stat.Rating, stat.Wins, stat.Losses, stat.Draws))
		return false
	})
	if rank == 0 {
		sb.WriteString("\n_No rated games yet. Finish a game to appear here._\n")
	}
	sb.WriteString("\n[Back to lobby](" + selfLink("") + ")\n")
	return sb.String()
}

func white(g *engine.Game) string {
	if g.White == "" {
		return "(open)"
	}
	return g.White
}

// short trims a bech32 address for compact display: g1abcdefgh...wxyz.
func short(addr string) string {
	if len(addr) <= 16 {
		return addr
	}
	return addr[:8] + "…" + addr[len(addr)-4:]
}

// --- Board rendering -------------------------------------------------

const (
	cellPx   = 48
	marginPx = 36
	stoneR   = cellPx/2 - 3
)

func boardDimPx(size int) int {
	return marginPx*2 + (size-1)*cellPx
}

func renderBoardSVG(b *engine.Board) string {
	dim := boardDimPx(b.Size)
	canvas := svg.NewCanvas(dim, dim)
	canvas.WithViewBox(0, 0, dim, dim)
	canvas.Append(svg.NewRectangle(0, 0, dim, dim, "#dcb35c"))

	for i := 0; i < b.Size; i++ {
		pos := marginPx + i*cellPx
		h := svg.NewPath(ufmt.Sprintf("M %d %d L %d %d", marginPx, pos, dim-marginPx, pos), "none")
		h.Attr.Stroke = "#3a2a1a"
		h.Attr.StrokeWidth = "2"
		canvas.Append(h)

		v := svg.NewPath(ufmt.Sprintf("M %d %d L %d %d", pos, marginPx, pos, dim-marginPx), "none")
		v.Attr.Stroke = "#3a2a1a"
		v.Attr.StrokeWidth = "2"
		canvas.Append(v)
	}

	for _, p := range starPoints(b.Size) {
		cx := marginPx + p[0]*cellPx
		cy := marginPx + p[1]*cellPx
		canvas.Append(svg.NewCircle(cx, cy, 4, "#3a2a1a"))
	}

	for y := 0; y < b.Size; y++ {
		for x := 0; x < b.Size; x++ {
			c := b.At(x, y)
			if c == engine.Empty {
				continue
			}
			cx := marginPx + x*cellPx
			cy := marginPx + y*cellPx
			fill, stroke := "#1a1a1a", "#000000"
			if c == engine.White {
				fill, stroke = "#f5f0e6", "#555555"
			}
			stone := svg.NewCircle(cx, cy, stoneR, fill)
			stone.Attr.Stroke = stroke
			stone.Attr.StrokeWidth = "1.5"
			canvas.Append(stone)
		}
	}

	return canvas.Render("Liberties board")
}

// starPoints returns the traditional hoshi (handicap star point)
// coordinates for the standard sizes this game supports.
func starPoints(size int) [][2]int {
	switch size {
	case 9:
		return [][2]int{{2, 2}, {6, 2}, {4, 4}, {2, 6}, {6, 6}}
	case 13:
		return [][2]int{{3, 3}, {9, 3}, {6, 6}, {3, 9}, {9, 9}}
	default:
		return nil
	}
}
