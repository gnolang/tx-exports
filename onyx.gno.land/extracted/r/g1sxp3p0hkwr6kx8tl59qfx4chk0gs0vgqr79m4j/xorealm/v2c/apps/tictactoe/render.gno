package tictactoe

import (
	"strconv"
	"strings"

	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/svg/v0"

	"gno.land/r/g1sxp3p0hkwr6kx8tl59qfx4chk0gs0vgqr79m4j/xorealm/v2c/hub"
)

const renderLimit = 20

var (
	router   = mux.NewRouter()
	selfPath string
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	router.HandleFunc("", renderHome)
	router.HandleFunc("game/{id}", renderGame)
}

// Render returns the home page ("") or one game ("game/<id>").
func Render(path string) string { return router.Render(path) }

func local() string { return strings.TrimPrefix(selfPath, "gno.land") }

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# Tic-tac-toe vs an on-chain AI\n\n")
	b.WriteString("You play X and move first. In the same transaction the AI answers: a neural net on the XORealm Model Hub (SHA-256 `" + ModelSha256[:16] + "…`) scores all nine cells and plays the best empty one. Every AI move has a receipt you can replay for free.\n\n")
	b.WriteString("Play: `NewGame()` returns a game ID, then `Move(gameID, cell)` with cells 0..8, row by row.\n\n")
	b.WriteString("| Game | Player | State | Moves |\n|---|---|---|---|\n")
	games.ReverseIterateByOffset(0, renderLimit, func(k string, v any) bool {
		g := v.(*game)
		b.WriteString("| [" + strconv.Itoa(g.id) + "](" + local() + ":game/" + strconv.Itoa(g.id) + ") | " + g.player.String() +
			" | " + stateNames[g.state] + " | " + strconv.Itoa(len(g.moves)) + " |\n")
		return false
	})
	b.WriteString("\n" + strconv.Itoa(games.Size()) + " game(s).\n")
	res.Write(b.String())
}

// drawBoard renders the board as an SVG image: 100x100 cells, X as two
// crossed bars, O as a ring.
func drawBoard(board [9]int) string {
	c := svg.NewCanvas(300, 300).WithViewBox(0, 0, 300, 300)
	c.Append(svg.NewRectangle(0, 0, 300, 300, "#111"))
	for k := 1; k < 3; k++ {
		c.Append(svg.NewRectangle(100*k-2, 0, 4, 300, "#555"), svg.NewRectangle(0, 100*k-2, 300, 4, "#555"))
	}
	for i := 0; i < 9; i++ {
		x, y := 100*(i%3), 100*(i/3)
		switch board[i] {
		case X:
			c.Append(svg.NewPolygon(pts(x+20, y+28, x+28, y+20, x+80, y+72, x+72, y+80), "#f5f5f5"),
				svg.NewPolygon(pts(x+72, y+20, x+80, y+28, x+28, y+80, x+20, y+72), "#f5f5f5"))
		case O:
			c.Append(svg.NewCircle(x+50, y+50, 32, "#4fc3f7"), svg.NewCircle(x+50, y+50, 24, "#111"))
		}
	}
	return c.Render("tic-tac-toe board")
}

// pts formats x,y pairs as SVG polygon points.
func pts(xy ...int) string {
	var b strings.Builder
	for i := 0; i < len(xy); i += 2 {
		if i > 0 {
			b.WriteString(" ")
		}
		b.WriteString(strconv.Itoa(xy[i]) + "," + strconv.Itoa(xy[i+1]))
	}
	return b.String()
}

func renderGame(res *mux.ResponseWriter, req *mux.Request) {
	id, err := strconv.Atoi(req.GetVar("id"))
	if err != nil || strconv.Itoa(id) != req.GetVar("id") || !games.Has(key(id)) {
		res.Write("# Game not found\n")
		return
	}
	g := get(id)
	var b strings.Builder
	b.WriteString("# Game " + strconv.Itoa(id) + ": " + stateNames[g.state] + "\n\n")
	b.WriteString(drawBoard(g.board) + "\n\n")
	b.WriteString("Player " + g.player.String() + " (X) vs hub model " + strconv.Itoa(g.model) + " (O), SHA-256 `" + ModelSha256 + "`.\n\n")
	b.WriteString("| # | By | Cell | Model scores (cells 0..8) | Replay |\n|---|---|---|---|---|\n")
	for i, m := range g.moves {
		by, sc, rp := "you (X)", "", ""
		if m.by == O {
			by = "AI (O)"
			sc = hub.JoinInts(m.scores)
			rp = "`" + selfPath + ".Replay(" + strconv.Itoa(id) + ", " + strconv.Itoa(i+1) + ")`"
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + by + " | " + strconv.Itoa(m.cell) + " | " + sc + " | " + rp + " |\n")
	}
	b.WriteString("\nReplay any AI move for free: `gnokey query vm/qeval -remote <RPC> -data '" + selfPath + ".Replay(<game>, <move>)'`.\n")
	res.Write(b.String())
}
