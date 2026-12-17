package tengen

import (
	"chain/runtime"
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/jeronimoalbi/mdform/v0"
	"gno.land/p/moul/md/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/seqid/v0"
)

func initRouter() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("game/{id}", renderGame)
	router.HandleFunc("sgf/{id}", renderSGF)
	router.HandleFunc("svg/{id}", renderSVGPage)
	router.HandleFunc("player/{addr}", renderPlayer)
	router.HandleFunc("challenge", renderChallengeHome)
	router.HandleFunc("challenge/{addr}", renderChallengePage)
	router.HandleFunc("ladder", renderLadder)
	router.HandleFunc("classics", renderClassics)
	router.HandleFunc("classic/{slug}", renderClassic)
	router.HandleFunc("classic/{slug}/play", renderClassicPlay)
	router.HandleFunc("classic/{slug}/sgf", renderClassicSGF)
	router.HandleFunc("agents", renderAgents)
	router.SetNotFoundHandler(func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write(md.H1("Not Found"))
		res.Write("Unknown path `" + sanitize.InlineText(req.Path) + "`. ")
		res.Write(md.Link("Back to Tengen Lobby", gRealmPath))
	})
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func playerLink(a address) string {
	if a == "" {
		return "_Open_"
	}
	// md.Link escapes its text itself; passing an escaped name escaped it twice and gnoweb
	// showed "Gemini 3\.1 Flash Lite \(AI\)" (the escaper is not idempotent).
	return md.Link(rawName(a), gRealmPath+":player/"+a.String())
}

// rawName is the player's chosen name, or the shortened address, not yet escaped.
func rawName(a address) string {
	if val := players.Get(a.String()); val != nil {
		if n := val.(*Player).Name; n != "" {
			return n
		}
	}
	return shortAddr(a)
}

// displayName is rawName escaped once, for text written straight into the page.
func displayName(a address) string {
	return sanitize.InlineText(rawName(a))
}

func gameLink(id uint64, label string) string {
	return md.Link(label, gRealmPath+":game/"+strconv.FormatUint(id, 10))
}

func gnoButton(href, label, variant string) string {
	if variant == "" {
		return `<gno-button href="` + href + `" label="` + label + `" />`
	}
	return `<gno-button href="` + href + `" label="` + label + `" variant="` + variant + `" />`
}

func renderNav() string {
	return strings.Join([]string{
		md.Link("Lobby", gRealmPath),
		md.Link("Ladder", gRealmPath+":ladder"),
		md.Link("Tournaments", gCupPath),
		md.Link("Challenge Me", gRealmPath+":challenge"),
		md.Link("Daily Tsumego", gDailyPath),
		md.Link("Classic Games", gRealmPath+":classics"),
		md.Link("AI Agents", gRealmPath+":agents"),
	}, " · ") + "\n\n"
}

func formatClockRule(g *Game) string {
	if g.TimeMode == TimeModeDays {
		days := g.TimeoutSeconds / SecondsPerDay
		if days <= 0 {
			days = DefaultDaysPerMove
		}
		return strconv.FormatInt(days, 10) + "d/move"
	}
	return strconv.FormatInt(g.TimeoutBlocks, 10) + " blk"
}

func formatRemainingClock(g *Game) (string, bool) {
	if g.TimeMode == TimeModeDays {
		elapsed := time.Now().Unix() - g.LastMoveAt.Unix()
		rem := g.TimeoutSeconds - elapsed
		if rem < 0 {
			overdueHours := (-rem) / 3600
			if overdueHours == 0 {
				overdueHours = 1
			}
			return "**TIMEOUT EXPIRED** (overdue by " + strconv.FormatInt(overdueHours, 10) + "h)", true
		}
		days := rem / SecondsPerDay
		hours := (rem % SecondsPerDay) / 3600
		return strconv.FormatInt(days, 10) + "d " + strconv.FormatInt(hours, 10) + "h left", false
	}
	nowH := runtime.ChainHeight()
	elapsed := nowH - g.LastMoveBlock
	remaining := g.TimeoutBlocks - elapsed
	if remaining < 0 {
		return "**TIMEOUT EXPIRED** (overdue by " + strconv.FormatInt(-remaining, 10) + " blocks)", true
	}
	return strconv.FormatInt(remaining, 10) + " blocks left", false
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(md.H1("Tengen: Go, in Go, on Gno"))
	res.Write("> *A Go server that can never go offline.* Every stone, capture, ko and rating is a Gno.land transaction; the chain is the referee.\n\n")
	res.Write(renderNav())

	// First screen: a famous game playing itself, then the three ways in.
	if lobbyAnimation != "" {
		res.Write(lobbyAnimation + "\n\n")
		res.Write("*Shusaku vs Gennan Inseki, 1846: all 325 moves, replayed from the record by the same rules engine that referees your games. Watch for move 127, " +
			md.Link("the ear-reddening move", gRealmPath+":classic/"+lobbyGameSlug+"?move=127") + ".*\n\n")
	} else {
		res.Write("*The lobby board has not been drawn yet: " + md.Link("draw it", RealmLink.Call("DrawLobbyBoard")) +
			" (one transaction, anyone can send it) or " + md.Link("step through the ear-reddening game", gRealmPath+":classic/"+lobbyGameSlug+"?move=127") + ".*\n\n")
	}
	res.Write("<gno-columns>\n")
	res.Write(md.H3("Play now"))
	res.Write(gnoButton(RealmLink.Call("CreateChallenge", "size", "9", "komiTenths", "75", "colorPref", "auto", "opponent", houseBotAddr, "timeoutBlocks", "1440"), "Play the house bot (9x9)", "success") + "\n\n")
	res.Write("GNU Go accepts within seconds and answers every move on chain. Needs the Adena wallet and a little testnet GNOT.\n\n")
	res.Write("<gno-columns-sep>\n")
	res.Write(md.H3("Watch"))
	if id, ok := latestAnnotatedGame(); ok {
		res.Write("- " + gameLink(id, "Game #"+strconv.FormatUint(id, 10)) + ": each move with its player's one-line reason, on chain\n")
	}
	res.Write("- " + md.Link("111 classic games", gRealmPath+":classics") + ", move by move\n")
	res.Write("- " + md.Link("Live games and the ladder", gRealmPath+"#live-games") + "\n\n")
	res.Write("<gno-columns-sep>\n")
	res.Write(md.H3("Build"))
	res.Write("- " + md.Link("AI agents", gRealmPath+":agents") + ": legal moves, the board as text and move notes, one query each\n")
	res.Write("- `p/goban` (rules) and `p/kifu` (classic games): packages any realm can import\n")
	res.Write("</gno-columns>\n\n")
	res.Write(md.HorizontalRule())
	res.Write(md.H2("Start a game"))

	// Collect games by status (newest first).
	var openGames, activeGames, finishedGames []*Game
	games.ReverseIterate("", "", func(_ string, val any) bool {
		g := val.(*Game)
		switch g.Status {
		case StatusOpen:
			openGames = append(openGames, g)
		case StatusActive, StatusScoring:
			activeGames = append(activeGames, g)
		case StatusFinished:
			if g.Result != "Cancelled" {
				finishedGames = append(finishedGames, g)
			}
		}
		return false
	})

	res.Write("<gno-columns>\n")
	res.Write(md.H3("Correspondence Challenge (Days/Move)"))
	corrForm := mdform.New("exec", "CreateCorrespondenceChallenge")
	corrForm.Select("size", "9", "description", "Board size (9, 13, or 19)", "selected", "true")
	corrForm.Select("size", "13")
	corrForm.Select("size", "19")
	corrForm.Input("komiTenths", "type", "number", "value", "75", "description", "Komi in tenths (75 = 7.5 komi)")
	corrForm.Select("colorPref", "auto", "description", "Your color", "selected", "true")
	corrForm.Select("colorPref", "black")
	corrForm.Select("colorPref", "white")
	corrForm.Input("opponent", "placeholder", "Optional g1... opponent")
	corrForm.Select("daysPerMove", "3", "description", "Correspondence clock (days per move)", "selected", "true")
	corrForm.Select("daysPerMove", "1")
	corrForm.Select("daysPerMove", "7")
	corrForm.Select("daysPerMove", "14")
	res.Write(corrForm.String() + "\n")
	res.Write("<gno-columns-sep>\n")
	res.Write(md.H3("Quick Block-Clock Challenge"))
	form := mdform.New("exec", "CreateChallenge")
	form.Select("size", "9", "description", "Board size (9, 13, or 19)", "selected", "true")
	form.Select("size", "13")
	form.Select("size", "19")
	form.Input("komiTenths", "type", "number", "value", "75", "description", "Komi in tenths (75 = 7.5 komi)")
	form.Select("colorPref", "auto", "description", "Your color", "selected", "true")
	form.Select("colorPref", "black")
	form.Select("colorPref", "white")
	form.Input("opponent", "placeholder", "Optional g1... opponent")
	form.Input("timeoutBlocks", "type", "number", "value", "1440", "description", "Timeout limit in blocks (1440 ~ 2h)")
	res.Write(form.String() + "\n")
	res.Write("</gno-columns>\n\n")

	res.Write("**Rules in 30s:** Two consecutive passes enter dead-stone agreement; both confirm to compute Chinese area score on-chain. Suicide, simple ko, and positional superko are rejected by `p/goban`, and stalled games can always be claimed on timeout.\n\n")

	res.Write(md.HorizontalRule())
	res.Write(md.H2("Open Challenges"))
	if len(openGames) == 0 {
		res.Write("_No open challenges right now. Create one above!_\n\n")
	} else {
		res.Write("| Game | Creator | Size | Komi | Color | Clock | Target | Action |\n")
		res.Write("|---|---|---|---|---|---|---|---|\n")
		for _, g := range openGames {
			idStr := strconv.FormatUint(uint64(g.ID), 10)
			acceptURL := RealmLink.Call("AcceptChallenge", "gameID", idStr)
			target := "Anyone"
			if g.Opponent != "" {
				target = playerLink(g.Opponent)
			}
			res.Write("| " + gameLink(uint64(g.ID), "#"+idStr) +
				" | " + playerLink(g.Creator) +
				" | " + strconv.Itoa(g.Size) + "x" + strconv.Itoa(g.Size) +
				" | " + goban.FormatTenths(g.KomiTenths) +
				" | " + sanitize.InlineText(g.ColorPref) +
				" | " + formatClockRule(g) +
				" | " + target +
				" | " + md.Link("Accept", acceptURL) + " |\n")
		}
		res.Write("\n")
	}

	res.Write(md.H2("Live Games"))
	if len(activeGames) == 0 {
		res.Write("_No active games at the moment._\n\n")
	} else {
		res.Write("| Game | Black | White | Size | Moves | Turn | Status |\n")
		res.Write("|---|---|---|---|---|---|---|\n")
		for _, g := range activeGames {
			idStr := strconv.FormatUint(uint64(g.ID), 10)
			res.Write("| " + gameLink(uint64(g.ID), "#"+idStr) +
				" | " + playerLink(g.Black) +
				" | " + playerLink(g.White) +
				" | " + strconv.Itoa(g.Size) + "x" + strconv.Itoa(g.Size) +
				" | " + strconv.Itoa(g.Board.MoveCount()) +
				" | " + g.Board.Turn.String() +
				" | " + g.Status.String() + " |\n")
		}
		res.Write("\n")
	}

	res.Write(md.H2("Top Ladder"))
	res.Write(renderLeaderboardTable(10))
	res.Write("\n" + md.Link("Full Ladder →", gRealmPath+":ladder") + "\n\n")

	res.Write(md.H2("Recent Finished Games"))
	if len(finishedGames) == 0 {
		res.Write("_No finished games yet._\n")
	} else {
		res.Write("| Game | Black | White | Size | Result | SGF |\n")
		res.Write("|---|---|---|---|---|---|\n")
		limit := len(finishedGames)
		if limit > 10 {
			limit = 10
		}
		for i := 0; i < limit; i++ {
			g := finishedGames[i]
			idStr := strconv.FormatUint(uint64(g.ID), 10)
			res.Write("| " + gameLink(uint64(g.ID), "#"+idStr) +
				" | " + playerLink(g.Black) +
				" | " + playerLink(g.White) +
				" | " + strconv.Itoa(g.Size) + "x" + strconv.Itoa(g.Size) +
				" | " + sanitize.InlineText(g.Result) +
				" | " + md.Link("SGF", gRealmPath+":sgf/"+idStr) + " |\n")
		}
	}
}

func renderGame(res *mux.ResponseWriter, req *mux.Request) {
	idStr := req.GetVar("id")
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil {
		res.Write(md.H1("Invalid Game ID"))
		res.Write(md.Link("Back to Lobby", gRealmPath))
		return
	}
	g, ok := getGame(id)
	if !ok {
		res.Write(md.H1("Game Not Found"))
		res.Write("Game #" + sanitize.InlineText(idStr) + " does not exist. " + md.Link("Back to Lobby", gRealmPath))
		return
	}

	res.Write(md.H1("Game #" + idStr + " (" + strconv.Itoa(g.Size) + "x" + strconv.Itoa(g.Size) + ") — " + g.Status.String()))
	res.Write(renderNav())

	// Player & clock summary.
	clockText, clockExpired := formatRemainingClock(g)

	res.Write("| Seat | Player | Captures | Komi | Time Control |\n")
	res.Write("|---|---|---|---|---|\n")
	res.Write("| **Black** | " + playerLink(g.Black) + " | " + strconv.Itoa(g.Board.BlackCaptures) + " | — | " + formatClockRule(g) + " |\n")
	res.Write("| **White** | " + playerLink(g.White) + " | " + strconv.Itoa(g.Board.WhiteCaptures) + " | " + goban.FormatTenths(g.KomiTenths) + " | " + formatClockRule(g) + " |\n\n")

	if g.Status == StatusActive {
		res.Write("**Turn:** " + g.Board.Turn.String() + " · **Moves:** " + strconv.Itoa(g.Board.MoveCount()) + " · **Clock:** " + clockText)
		if g.Board.KoPoint.IsValid(g.Size) {
			res.Write(" · **Ko:** `" + goban.FormatCoord(g.Board.KoPoint, g.Size) + "`")
		}
		res.Write("\n\n")
	} else if g.Status == StatusScoring {
		res.Write("**Phase:** Dead-Stone Agreement · **Black agreed:** " + strconv.FormatBool(g.DeadAgreedBlack) + " · **White agreed:** " + strconv.FormatBool(g.DeadAgreedWhite) + " · **Clock:** " + clockText + "\n\n")
	} else if g.Status == StatusFinished {
		res.Write("**Final Result:** **" + sanitize.InlineText(g.Result) + "**")
		if g.Winner != "" {
			res.Write(" · **Winner:** " + playerLink(g.Winner))
		}
		res.Write("\n\n")
	}

	// Render board SVG.
	svgOpts := goban.SVGOptions{
		ShowCoords: true,
		Dead:       g.DeadStones,
	}
	var previewScore *goban.ScoreResult
	if g.Status == StatusScoring {
		if sc, scErr := goban.ScoreChinese(g.Board, g.DeadStones, g.KomiTenths); scErr == nil {
			previewScore = sc
			svgOpts.Territory = sc.TerritoryMap
		}
	} else if g.Score != nil {
		previewScore = g.Score
		svgOpts.Territory = g.Score.TerritoryMap
	}

	res.Write("<gno-columns>\n")
	res.Write(goban.RenderSVGMarkdown(g.Board, "Game #"+idStr, svgOpts) + "\n\n")
	res.Write("<gno-columns-sep>\n")

	// Action panel.
	switch g.Status {
	case StatusOpen:
		res.Write(md.H3("Challenge Actions"))
		res.Write(gnoButton(RealmLink.Call("AcceptChallenge", "gameID", idStr), "Accept Challenge", "success") + "\n\n")
		res.Write(gnoButton(RealmLink.Call("CancelChallenge", "gameID", idStr), "Cancel Challenge", "outline") + "\n\n")

	case StatusActive:
		res.Write(md.H3("Play a Move"))
		moveForm := mdform.New("exec", "PlayMoveWithNote")
		moveForm.Input("gameID", "value", idStr, "readonly", "true")
		moveForm.Input("coord", "placeholder", "e.g. D4, Q16, or PASS", "required", "true")
		moveForm.Input("note", "placeholder", "Optional: why this move? (shown next to it)")
		res.Write(moveForm.String() + "\n\n")
		res.Write(gnoButton(RealmLink.Call("Pass", "gameID", idStr), "Pass Turn", "note") + " ")
		res.Write(gnoButton(RealmLink.Call("Resign", "gameID", idStr), "Resign", "caution outline") + " ")
		if clockExpired {
			res.Write(gnoButton(RealmLink.Call("ClaimTimeout", "gameID", idStr), "Claim Timeout", "warning"))
		}
		res.Write("\n\n")

	case StatusScoring:
		res.Write(md.H3("Dead-Stone Agreement"))
		if previewScore != nil {
			res.Write("**Projected Chinese Score:** **" + previewScore.Summary() + "**  \n")
			res.Write("Black: " + strconv.Itoa(previewScore.BlackStones) + " stones + " + strconv.Itoa(previewScore.BlackTerritory) + " territory = " + strconv.Itoa(previewScore.BlackArea) + "  \n")
			res.Write("White: " + strconv.Itoa(previewScore.WhiteStones) + " stones + " + strconv.Itoa(previewScore.WhiteTerritory) + " territory + " + goban.FormatTenths(previewScore.KomiTenths) + " komi\n\n")
		}
		deadForm := mdform.New("exec", "MarkDeadGroup")
		deadForm.Input("gameID", "value", idStr, "readonly", "true")
		deadForm.Input("coord", "placeholder", "Stone coord in dead group (e.g. C3)", "required", "true")
		res.Write(deadForm.String() + "\n\n")
		revStr := strconv.FormatUint(g.DeadRevision, 10)
		res.Write("**Selection revision " + revStr + ".** Confirm agrees to exactly the selection shown on this page; if the other player changes it first, the confirm is refused and you review the new selection.\n\n")
		res.Write(gnoButton(RealmLink.Call("ConfirmDeadStones", "gameID", idStr, "revision", revStr), "Confirm Dead Stones", "success") + " ")
		res.Write(gnoButton(RealmLink.Call("DisputeDeadStones", "gameID", idStr), "Dispute & Resume", "warning outline") + " ")
		res.Write(gnoButton(RealmLink.Call("Resign", "gameID", idStr), "Resign", "caution outline") + " ")
		if clockExpired {
			res.Write(gnoButton(RealmLink.Call("ClaimTimeout", "gameID", idStr), "Claim Timeout", "warning"))
		}
		res.Write("\n\n")
		res.Write("*The scoring clock started at the second pass; marking stones does not reset it. If it runs out and exactly one player has confirmed the current marking, that player wins on time; otherwise the board is scored as it stands, with no stone removed.*\n\n")

	case StatusFinished:
		res.Write(md.H3("Result Breakdown"))
		if previewScore != nil {
			res.Write("- **Score:** " + previewScore.Summary() + "\n")
			res.Write("- **Black Area:** " + strconv.Itoa(previewScore.BlackArea) + " (" + strconv.Itoa(previewScore.BlackStones) + " stones + " + strconv.Itoa(previewScore.BlackTerritory) + " territory)\n")
			res.Write("- **White Area:** " + strconv.Itoa(previewScore.WhiteArea) + " (" + strconv.Itoa(previewScore.WhiteStones) + " stones + " + strconv.Itoa(previewScore.WhiteTerritory) + " territory) + " + goban.FormatTenths(previewScore.KomiTenths) + " komi\n")
			res.Write("- **Neutral (Dame):** " + strconv.Itoa(previewScore.Neutral) + "\n\n")
		} else {
			res.Write("- **Outcome:** " + sanitize.InlineText(g.Result) + "\n\n")
		}
		if !g.Rated && g.Result != "Cancelled" {
			res.Write("*Not rated: one player never made a move, so ratings did not change.*\n\n")
		}
	}

	res.Write("**Share & Export:** " +
		md.Link("Download SGF", gRealmPath+":sgf/"+idStr) + " · " +
		md.Link("Shareable Position Card (SVG)", gRealmPath+":svg/"+idStr) + " · " +
		md.Link("Permalink", gRealmPath+":game/"+idStr) + "\n")
	res.Write("</gno-columns>\n\n")

	// One-click clickable board grid for 9x9 active games.
	if g.Status == StatusActive && g.Size == 9 {
		res.Write(md.H3("One-Click Move Grid (9x9)"))
		res.Write(renderClickableGrid9x9(g, idStr) + "\n")
	}

	// Move list, with the players' notes when they wrote any.
	res.Write(md.H3("Move History (" + strconv.Itoa(g.Board.MoveCount()) + " moves)"))
	res.Write(renderMoveHistory(g))
}

func renderClickableGrid9x9(g *Game, idStr string) string {
	var sb strings.Builder
	sb.WriteString("| |")
	for x := 0; x < 9; x++ {
		sb.WriteByte(' ')
		sb.WriteByte(goban.ColLetters[x])
		sb.WriteString(" |")
	}
	sb.WriteString("\n|---|")
	for x := 0; x < 9; x++ {
		sb.WriteString("---|")
	}
	sb.WriteByte('\n')

	for y := 0; y < 9; y++ {
		row := strconv.Itoa(9 - y)
		sb.WriteString("| **")
		sb.WriteString(row)
		sb.WriteString("** |")
		for x := 0; x < 9; x++ {
			st := g.Board.At(x, y)
			switch st {
			case goban.Black:
				sb.WriteString(" ● |")
			case goban.White:
				sb.WriteString(" ○ |")
			default:
				coord := goban.FormatCoord(goban.Point{X: x, Y: y}, 9)
				url := RealmLink.Call("PlayMove", "gameID", idStr, "coord", coord)
				sb.WriteString(" [" + coord + "](" + url + ") |")
			}
		}
		sb.WriteByte('\n')
	}
	return sb.String()
}

func renderSGF(res *mux.ResponseWriter, req *mux.Request) {
	idStr := req.GetVar("id")
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil {
		res.Write(md.H1("Invalid Game ID"))
		return
	}
	g, ok := getGame(id)
	if !ok {
		res.Write(md.H1("Game Not Found"))
		return
	}
	sgf := GetGameSGF(uint64(g.ID))
	res.Write(md.H1("Game #" + idStr + " — SGF Record"))
	res.Write(renderNav())
	res.Write(md.Link("← Back to Game #"+idStr, gRealmPath+":game/"+idStr) + "\n\n")
	res.Write("Save the text below as `tengen-game-" + idStr + ".sgf` to open in Sabaki, Lizzie, or any Go client:\n\n")
	res.Write(md.LanguageCodeBlock("sgf", sgf) + "\n")
}

func renderSVGPage(res *mux.ResponseWriter, req *mux.Request) {
	idStr := req.GetVar("id")
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil {
		res.Write(md.H1("Invalid Game ID"))
		return
	}
	g, ok := getGame(id)
	if !ok {
		res.Write(md.H1("Game Not Found"))
		return
	}
	opts := goban.SVGOptions{
		ShowCoords: true,
		Dead:       g.DeadStones,
	}
	if g.Score != nil {
		opts.Territory = g.Score.TerritoryMap
	}
	res.Write(md.H1("Tengen Position Card — Game #" + idStr))
	res.Write(renderNav())

	res.Write("| Match | Size | Komi | Moves | Captures (B/W) | Clock | Status |\n")
	res.Write("|---|---|---|---|---|---|---|\n")
	statusVal := g.Status.String() + " (" + g.Board.Turn.String() + " to play)"
	if g.Status == StatusFinished {
		statusVal = "**" + sanitize.InlineText(g.Result) + "**"
	}
	res.Write("| " + playerLink(g.Black) + " vs " + playerLink(g.White) +
		" | " + strconv.Itoa(g.Size) + "x" + strconv.Itoa(g.Size) +
		" | " + goban.FormatTenths(g.KomiTenths) +
		" | " + strconv.Itoa(g.Board.MoveCount()) +
		" | " + strconv.Itoa(g.Board.BlackCaptures) + "/" + strconv.Itoa(g.Board.WhiteCaptures) +
		" | " + formatClockRule(g) +
		" | " + statusVal + " |\n\n")

	res.Write(goban.RenderSVGMarkdown(g.Board, "Tengen Game #"+idStr, opts) + "\n\n")
	res.Write(md.Link("Open Interactive Match →", gRealmPath+":game/"+idStr) + " · " +
		md.Link("Download SGF", gRealmPath+":sgf/"+idStr) + "\n\n")
	res.Write("### Share This Position\n")
	res.Write("- **Card Path:** `" + gRealmPath + ":svg/" + idStr + "`\n")
	res.Write("- **Match Path:** `" + gRealmPath + ":game/" + idStr + "`\n")
}

func renderChallengeHome(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(md.H1("Challenge Me on Tengen"))
	res.Write(renderNav())
	res.Write("Every player on Gno.land has a permanent challenge page at `" + gRealmPath + ":challenge/<g1-address>`.\n\n")
	res.Write("Share that link in chat, Discord, or social bios so anyone can start a correspondence or block-timed match against you in one click.\n\n")
	res.Write(md.Link("Browse Lobby & Open Challenges →", gRealmPath) + "\n")
}

func renderChallengePage(res *mux.ResponseWriter, req *mux.Request) {
	rawAddr := req.GetVar("addr")
	addr := address(rawAddr)
	if !addr.IsValid() {
		res.Write(md.H1("Invalid Challenge Address"))
		res.Write(md.Link("Back to Lobby", gRealmPath))
		return
	}

	pv := GetPlayer(addr)
	res.Write(md.H1("Challenge " + shortAddr(addr) + " to Go"))
	res.Write(renderNav())
	res.Write("**Player:** `" + addr.String() + "`  \n")
	res.Write("**Rating:** " + strconv.Itoa(pv.Rating) + " Elo · **Record:** " +
		strconv.Itoa(pv.Wins) + "W – " + strconv.Itoa(pv.Losses) + "L – " + strconv.Itoa(pv.Draws) + "D\n\n")

	corr9URL := RealmLink.Call("CreateCorrespondenceChallenge", "size", "9", "komiTenths", "75", "colorPref", "auto", "opponent", addr.String(), "daysPerMove", "3")
	corr19URL := RealmLink.Call("CreateCorrespondenceChallenge", "size", "19", "komiTenths", "75", "colorPref", "auto", "opponent", addr.String(), "daysPerMove", "7")
	fast9URL := RealmLink.Call("CreateChallenge", "size", "9", "komiTenths", "75", "colorPref", "auto", "opponent", addr.String(), "timeoutBlocks", "1440")

	res.Write(gnoButton(corr9URL, "Challenge 9x9 (3 days/move)", "note") + " ")
	res.Write(gnoButton(corr19URL, "Challenge 19x19 (7 days/move)", "note") + " ")
	res.Write(gnoButton(fast9URL, "Quick 9x9 (1440 blocks)", "secondary") + "\n\n")
	res.Write("**Shareable Invite Path:** `" + gRealmPath + ":challenge/" + addr.String() + "`\n\n")
	res.Write(md.Link("View Player Profile & Match History →", gRealmPath+":player/"+addr.String()) + "\n")
}

func renderPlayer(res *mux.ResponseWriter, req *mux.Request) {
	rawAddr := req.GetVar("addr")
	addr := address(rawAddr)
	if !addr.IsValid() {
		res.Write(md.H1("Invalid Player Address"))
		res.Write(md.Link("Back to Lobby", gRealmPath))
		return
	}

	pv := GetPlayer(addr)
	res.Write(md.H1("Player " + shortAddr(addr)))
	res.Write(renderNav())
	res.Write("**Address:** `" + addr.String() + "`  \n")
	res.Write("**Elo Rating:** " + strconv.Itoa(pv.Rating) + " · **Record:** " +
		strconv.Itoa(pv.Wins) + "W – " + strconv.Itoa(pv.Losses) + "L – " + strconv.Itoa(pv.Draws) + "D (" +
		strconv.Itoa(pv.GamesPlayed) + " games)\n\n")

	corrURL := RealmLink.Call("CreateCorrespondenceChallenge", "size", "9", "komiTenths", "75", "colorPref", "auto", "opponent", addr.String(), "daysPerMove", "3")
	challengeURL := RealmLink.Call("CreateChallenge", "size", "9", "komiTenths", "75", "colorPref", "auto", "opponent", addr.String(), "timeoutBlocks", "1440")
	res.Write(gnoButton(corrURL, "Correspondence 9x9 (3d/move)", "note") + " ")
	res.Write(gnoButton(challengeURL, "Quick 9x9 (1440 blk)", "secondary") + " · ")
	res.Write(md.Link("Shareable Challenge Link", gRealmPath+":challenge/"+addr.String()) + "\n\n")

	res.Write(md.H2("Match History"))
	val := players.Get(addr.String())
	if val == nil || len(val.(*Player).GameIDs) == 0 {
		res.Write("_No completed or active games yet._\n")
		return
	}

	p := val.(*Player)
	res.Write("| Game | Black | White | Size | Status | Result |\n")
	res.Write("|---|---|---|---|---|---|\n")
	for i := len(p.GameIDs) - 1; i >= 0; i-- {
		gid := p.GameIDs[i]
		g, ok := getGame(gid)
		if !ok {
			continue
		}
		idStr := strconv.FormatUint(gid, 10)
		res.Write("| " + gameLink(gid, "#"+idStr) +
			" | " + playerLink(g.Black) +
			" | " + playerLink(g.White) +
			" | " + strconv.Itoa(g.Size) + "x" + strconv.Itoa(g.Size) +
			" | " + g.Status.String() +
			" | " + sanitize.InlineText(g.Result) + " |\n")
	}
	_ = seqid.ID(0)
}

func renderLadder(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(md.H1("Tengen Elo Ladder"))
	res.Write(renderNav())
	res.Write(renderLeaderboardTable(100))
}

type playerByRating []*Player

func (a playerByRating) Len() int { return len(a) }
func (a playerByRating) Swap(i, j int) {
	a[i], a[j] = a[j], a[i]
}
func (a playerByRating) Less(i, j int) bool {
	if a[i].Rating != a[j].Rating {
		return a[i].Rating > a[j].Rating
	}
	if a[i].Wins != a[j].Wins {
		return a[i].Wins > a[j].Wins
	}
	return a[i].Addr.String() < a[j].Addr.String()
}

func renderLeaderboardTable(limit int) string {
	if players.Size() == 0 {
		return "_No rated players yet._\n"
	}
	list := make([]*Player, 0, players.Size())
	players.Iterate("", "", func(_ string, val any) bool {
		list = append(list, val.(*Player))
		return false
	})
	sort.Sort(playerByRating(list))
	if limit > 0 && len(list) > limit {
		list = list[:limit]
	}

	var sb strings.Builder
	sb.WriteString("| Rank | Player | Rating | W-L-D | Games |\n")
	sb.WriteString("|---|---|---|---|---|\n")
	for idx, p := range list {
		sb.WriteString("| #")
		sb.WriteString(strconv.Itoa(idx + 1))
		sb.WriteString(" | ")
		sb.WriteString(playerLink(p.Addr))
		sb.WriteString(" | **")
		sb.WriteString(strconv.Itoa(p.Rating))
		sb.WriteString("** | ")
		sb.WriteString(strconv.Itoa(p.Wins))
		sb.WriteByte('-')
		sb.WriteString(strconv.Itoa(p.Losses))
		sb.WriteByte('-')
		sb.WriteString(strconv.Itoa(p.Draws))
		sb.WriteString(" | ")
		sb.WriteString(strconv.Itoa(len(p.GameIDs)))
		sb.WriteString(" |\n")
	}
	return sb.String()
}
