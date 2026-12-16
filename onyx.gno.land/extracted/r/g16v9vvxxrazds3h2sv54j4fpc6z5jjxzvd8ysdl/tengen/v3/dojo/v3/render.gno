package dojo

import (
	"strconv"
	"strings"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/jeronimoalbi/mdform/v0"
	"gno.land/p/moul/md/v0"
)

const (
	gRealmPath  = "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3/dojo/v3"
	gTengenPath = "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3"
	gEnginePath = "/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/engine/v2"
)

// Render serves the dojo in gnoweb: the home page, or "game/<id>".
func Render(path string) string {
	if strings.HasPrefix(path, "game/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "game/"))
		if err != nil || games.Get(key(id)) == nil {
			return md.H1("Not found") + md.Link("Back to the dojo", gRealmPath)
		}
		return renderGame(mustGame(id))
	}
	return renderHome()
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString(md.H1("Tengen Dojo: play Go against the chain"))
	sb.WriteString("Your opponent is not a server. It is [`p/engine`](" + gEnginePath + "), a small Go player written in Gno that runs inside the chain: " +
		"every time you move, the same transaction asks the engine for its answer and plays it. No bot key, no machine to keep running, nothing that can go offline. " +
		"It plays at a beginner's level and always the same way in the same position, so anyone can recompute its choice.\n\n")
	sb.WriteString("**Rules:** 9×9, the rules of [`p/goban`](/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban) (captures, suicide, ko, positional superko). " +
		"Two passes end the game; it is scored by area with every stone on the board counted as alive (Tromp–Taylor), komi 7.5. Capture dead stones before you pass.\n\n")
	pw, ew, plies := Stats()
	sb.WriteString(md.H2("Record"))
	sb.WriteString("Players " + strconv.Itoa(pw) + " · Engine " + strconv.Itoa(ew) + " · " + strconv.Itoa(plies) + " moves played on chain\n\n")
	sb.WriteString(md.H2("Start a game"))
	form := mdform.New("exec", "NewGame")
	form.Input("color", "placeholder", "black or white", "value", "black")
	sb.WriteString(form.String() + "\n\n")
	sb.WriteString(md.H2("Recent games"))
	n := 0
	games.ReverseIterate("", "", func(_ string, v interface{}) bool {
		g := v.(*game)
		status := "in progress"
		if g.Over {
			status = g.Result
		}
		sb.WriteString("- " + md.Link("Game #"+strconv.Itoa(g.ID), gRealmPath+":game/"+strconv.Itoa(g.ID)) +
			" · " + shortAddr(g.Player) + " as " + strings.ToLower(g.PlayerColor.String()) + " · " + strconv.Itoa(g.Board.MoveCount()) + " moves · " + status + "\n")
		n++
		return n >= 20
	})
	if n == 0 {
		sb.WriteString("No games yet.\n")
	}
	sb.WriteString("\nThis is the third dojo. Like the second it runs `engine/v2`, which picks exactly the same moves as the first engine for about a third of the gas. " +
		"What changed is who can touch a game: the earlier dojos returned a live board to any realm that asked, and a method call on it could pass in someone's open game; this one returns copies. " +
		"Earlier games stay at " + md.Link("the first dojo", "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3/dojo") + " and " + md.Link("the second", "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3/dojo/v2") + ".\n")
	sb.WriteString("\n" + md.Link("Back to the Tengen lobby", gTengenPath) + "\n")
	return sb.String()
}

func renderGame(g *game) string {
	var sb strings.Builder
	sb.WriteString(md.H1("Dojo game #" + strconv.Itoa(g.ID)))
	sb.WriteString(shortAddr(g.Player) + " plays " + strings.ToLower(g.PlayerColor.String()) + " against the chain's engine. ")
	if g.Over {
		sb.WriteString("**Result: " + g.Result + "**")
		if g.PlayerWon {
			sb.WriteString(" (the player won)")
		} else {
			sb.WriteString(" (the engine won)")
		}
		sb.WriteString(".\n\n")
	} else {
		sb.WriteString("In progress, your move.\n\n")
	}
	opts := goban.SVGOptions{ShowCoords: true}
	if g.Board.HasLastMove && !g.Board.LastMove.Pass {
		opts.Markers = []goban.Marker{{Point: g.Board.LastMove.Point, Kind: "circle"}}
	}
	if g.Over {
		if res, err := goban.ScoreChinese(g.Board, nil, KomiTenths); err == nil {
			opts.Territory = res.TerritoryMap
		}
	}
	sb.WriteString(goban.RenderSVGMarkdown(g.Board, "Dojo game "+strconv.Itoa(g.ID), opts) + "\n\n")
	if !g.Over {
		form := mdform.New("exec", "Play")
		form.Input("id", "value", strconv.Itoa(g.ID), "readonly", "true")
		form.Input("coord", "placeholder", "e.g. E5, or pass", "required", "true")
		sb.WriteString(form.String() + "\n\n")
	}
	sb.WriteString(md.H2("Moves"))
	for i, mv := range g.Board.Moves {
		c := "pass"
		if !mv.Pass {
			c = goban.FormatCoord(mv.Point, BoardSize)
		}
		who := "you"
		if mv.Color != g.PlayerColor {
			who = "engine"
		}
		line := strconv.Itoa(i+1) + ". " + mv.Color.Char() + " " + c + " (" + who
		if who == "engine" && i < len(g.Reasons) {
			line += ": " + g.Reasons[i]
		}
		sb.WriteString(line + ")  \n")
	}
	sb.WriteString("\n" + md.Link("Back to the dojo", gRealmPath) + "\n")
	return sb.String()
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 12 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}
