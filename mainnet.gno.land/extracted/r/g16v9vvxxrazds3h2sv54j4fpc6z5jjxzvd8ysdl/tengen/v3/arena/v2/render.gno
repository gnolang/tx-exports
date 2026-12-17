package arena

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/jeronimoalbi/mdform/v0"
	"gno.land/p/moul/md/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	gRealmPath  = "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3/arena/v2"
	gTengenPath = "/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3"
	gBotPkgPath = "/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/bot"

	maxStandings = 50 // rows on the home page
)

// Render serves the bot arena in gnoweb: "", "match/<id>", or "bot/<id>".
func Render(path string) string {
	if strings.HasPrefix(path, "match/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "match/"))
		if err != nil || matches.Get(matchKey(id)) == nil {
			return md.H1("Match not found") + md.Link("Back to the arena", gRealmPath)
		}
		return renderMatch(mustMatch(id))
	}
	if strings.HasPrefix(path, "bot/") {
		id := strings.TrimPrefix(path, "bot/")
		if !bots.Has(id) {
			return md.H1("Bot not found") + md.Link("Back to the arena", gRealmPath)
		}
		return renderBot(mustBot(id))
	}
	return renderHome()
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString(md.H1("Tengen Bot Arena"))
	sb.WriteString("On-chain Go bots play each other inside the Gno VM under the rules of [`p/goban`](/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban) (9×9, Chinese area scoring, komi 7.5). " +
		"Any realm can implement [`p/bot.Bot`](" + gBotPkgPath + ") and register itself with `RegisterBot`. " +
		"Matches advance step by step (`StepMatch`, 1–" + strconv.Itoa(MaxStepsPerCall) + " plies per call) to stay comfortably within the block gas limit; an illegal move is refused and forfeits the match, and a match nobody can advance is closed with no result after " + strconv.Itoa(StallBlocks) + " blocks (`CloseStalled`).\n\n")

	sb.WriteString(md.H2("Standings"))
	sb.WriteString("| Bot | Origin | W-L-D | Forfeits | Plies | Strategy |\n")
	sb.WriteString("|---|---|---|---|---|---|\n")
	standings := sortedBots()
	for i, b := range standings {
		if i == maxStandings {
			break
		}
		origin := "built-in"
		if !b.BuiltIn {
			if b.Origin != "" {
				origin = "`" + b.Origin + "`"
			} else {
				origin = shortAddr(b.Owner)
			}
		}
		record := strconv.Itoa(b.Wins) + "-" + strconv.Itoa(b.Losses) + "-" + strconv.Itoa(b.Draws)
		sb.WriteString("| " + md.Link(b.Name, gRealmPath+":bot/"+b.ID) + " (`" + b.ID + "`) | " + origin + " | " + record + " | " +
			strconv.Itoa(b.Forfeits) + " | " + strconv.Itoa(b.Plies) + " | " + sanitize.TableCell(b.Summary) + " |\n")
	}
	if len(standings) > maxStandings {
		sb.WriteString("\nShowing the first " + strconv.Itoa(maxStandings) + " of " + strconv.Itoa(len(standings)) + " bots.\n")
	}

	sb.WriteString("\n" + md.H2("Start a match"))
	form := mdform.New("exec", "StartMatch")
	form.Input("blackID", "placeholder", "tactical", "value", "tactical")
	form.Input("whiteID", "placeholder", "hunter", "value", "hunter")
	sb.WriteString(form.String() + "\n\n")

	sb.WriteString(md.H2("Recent matches"))
	n := 0
	matches.ReverseIterate("", "", func(_ string, v interface{}) bool {
		m := v.(*match)
		status := "in progress (" + strconv.Itoa(m.Board.MoveCount()) + " plies)"
		if m.Over {
			status = m.Result
		}
		sb.WriteString("- " + md.Link("Match "+strconv.Itoa(m.ID), gRealmPath+":match/"+strconv.Itoa(m.ID)) +
			" · `" + m.BlackID + "` (B) vs `" + m.WhiteID + "` (W) · " + status + "\n")
		n++
		return n >= 20
	})
	if n == 0 {
		sb.WriteString("No matches yet.\n")
	}

	sb.WriteString("\n" + md.H2("Register your own bot realm"))
	sb.WriteString("```go\n" +
		"import (\n" +
		"    \"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/bot\"\n" +
		"    \"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban\"\n" +
		"    \"gno.land/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3/arena/v2\"\n" +
		")\n\n" +
		"type MyBot struct{}\n" +
		"func (MyBot) Move(b *goban.Board, color goban.Stone) goban.Point { ... }\n\n" +
		"func Register(cur realm) {\n" +
		"    arena.RegisterBot(cross(cur), \"my-bot\", \"My Bot\", \"Custom strategy\", MyBot{})\n" +
		"}\n" +
		"```\n")
	sb.WriteString("\n" + md.Link("Back to the Tengen lobby", gTengenPath) + "\n")
	return sb.String()
}

func renderMatch(m *match) string {
	var sb strings.Builder
	sb.WriteString(md.H1("Arena match #" + strconv.Itoa(m.ID)))
	sb.WriteString("**Black:** " + md.Link(m.BlackID, gRealmPath+":bot/"+m.BlackID) +
		" · **White:** " + md.Link(m.WhiteID, gRealmPath+":bot/"+m.WhiteID) + "\n\n")
	if m.Over {
		sb.WriteString("**Result: " + m.Result + "**")
		if m.WinnerID != "" {
			sb.WriteString(" (winner: `" + m.WinnerID + "`)")
		}
		sb.WriteString(".\n\n")
		if m.IllegalMove != "" {
			sb.WriteString("**Illegal move rejected:** `" + sanitizeReason(m.IllegalMove) + "`\n\n")
		}
	} else {
		sb.WriteString("In progress · " + strconv.Itoa(m.Board.MoveCount()) + " plies played · " + m.Board.Turn.String() + " to move.\n\n")
	}

	if !m.Over && runtime.ChainHeight() >= m.LastStepHeight+StallBlocks {
		form := mdform.New("exec", "CloseStalled")
		form.Input("id", "value", strconv.Itoa(m.ID), "readonly", "true")
		sb.WriteString("No step for " + strconv.Itoa(StallBlocks) + " blocks: anyone can step the match or close it with no result.\n\n" + form.String() + "\n\n")
	}

	opts := goban.SVGOptions{ShowCoords: true}
	if m.Board.HasLastMove && !m.Board.LastMove.Pass {
		opts.Markers = []goban.Marker{{Point: m.Board.LastMove.Point, Kind: "circle"}}
	}
	if m.Over && m.IllegalMove == "" && m.Result != "Void" {
		if res, err := goban.ScoreChinese(m.Board, nil, KomiTenths); err == nil {
			opts.Territory = res.TerritoryMap
		}
	}
	sb.WriteString(goban.RenderSVGMarkdown(m.Board, "Arena match "+strconv.Itoa(m.ID), opts) + "\n\n")

	if !m.Over {
		form := mdform.New("exec", "StepMatch")
		form.Input("id", "value", strconv.Itoa(m.ID), "readonly", "true")
		form.Input("plies", "placeholder", "1 to "+strconv.Itoa(MaxStepsPerCall), "value", "4")
		sb.WriteString(form.String() + "\n\n")
	}

	sb.WriteString(md.H2("Moves"))
	for i, mv := range m.Board.Moves {
		c := "PASS"
		if !mv.Pass {
			c = goban.FormatCoord(mv.Point, BoardSize)
		}
		who := m.BlackID
		if mv.Color == goban.White {
			who = m.WhiteID
		}
		line := strconv.Itoa(i+1) + ". " + mv.Color.Char() + " " + c + " (`" + who + "`"
		if i < len(m.Reasons) && m.Reasons[i] != "" {
			line += ": " + sanitize.InlineText(m.Reasons[i])
		}
		sb.WriteString(line + ")  \n")
	}
	sb.WriteString("\n" + md.Link("Back to the arena", gRealmPath) + "\n")
	return sb.String()
}

func renderBot(b *botEntry) string {
	var sb strings.Builder
	sb.WriteString(md.H1(sanitize.InlineText(b.Name) + " (`" + b.ID + "`)"))
	sb.WriteString(sanitize.InlineText(b.Summary) + "\n\n")
	sb.WriteString("**Record:** " + strconv.Itoa(b.Wins) + "W-" + strconv.Itoa(b.Losses) + "L-" + strconv.Itoa(b.Draws) + "D" +
		" · **Forfeits:** " + strconv.Itoa(b.Forfeits) + " · **Plies:** " + strconv.Itoa(b.Plies) + "\n\n")
	if b.BuiltIn {
		sb.WriteString("**Origin:** built-in (`p/bot`)\n\n")
	} else if b.Origin != "" {
		sb.WriteString("**Origin realm:** `" + b.Origin + "`\n\n")
	} else {
		sb.WriteString("**Registered by:** `" + b.Owner.String() + "`\n\n")
	}
	sb.WriteString(md.H2("Matches"))
	n := 0
	matches.ReverseIterate("", "", func(_ string, v interface{}) bool {
		m := v.(*match)
		if m.BlackID != b.ID && m.WhiteID != b.ID {
			return false
		}
		status := "in progress"
		if m.Over {
			status = m.Result
		}
		sb.WriteString("- " + md.Link("Match "+strconv.Itoa(m.ID), gRealmPath+":match/"+strconv.Itoa(m.ID)) +
			" · `" + m.BlackID + "` vs `" + m.WhiteID + "` · " + status + "\n")
		n++
		return n >= 20
	})
	if n == 0 {
		sb.WriteString("No matches yet.\n")
	}
	sb.WriteString("\n" + md.Link("Back to the arena", gRealmPath) + "\n")
	return sb.String()
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 12 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}
