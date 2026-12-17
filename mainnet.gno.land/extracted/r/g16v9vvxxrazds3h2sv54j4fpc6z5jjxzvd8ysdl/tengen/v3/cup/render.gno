package cup

import (
	"strconv"
	"strings"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/jeronimoalbi/mdform/v0"
	"gno.land/p/moul/md/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/r/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/tengen/v3"
)

func initRouter() {
	router = mux.NewRouter()
	router.HandleFunc("", renderCupList)
	router.HandleFunc("cup/{id}", renderCupDetail)
	router.SetNotFoundHandler(func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write(md.H1("Tournament Not Found"))
		res.Write("Unknown path `" + sanitize.InlineText(req.Path) + "`. ")
		res.Write(md.Link("Back to Tengen Cups", gRealmPath))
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
		return "_BYE_"
	}
	return md.Link(shortAddr(a), gTengenPath+":player/"+a.String())
}

func formatPoints(ptsX2 int) string {
	whole := ptsX2 / 2
	if ptsX2%2 == 0 {
		return strconv.Itoa(whole)
	}
	return strconv.Itoa(whole) + ".5"
}

func gnoButton(href, label, variant string) string {
	if variant == "" {
		return `<gno-button href="` + href + `" label="` + label + `" />`
	}
	return `<gno-button href="` + href + `" label="` + label + `" variant="` + variant + `" />`
}

func renderNav() string {
	return strings.Join([]string{
		md.Link("All Tournaments", gRealmPath),
		md.Link("Match Lobby", gTengenPath),
		md.Link("Ladder", gTengenPath+":ladder"),
		md.Link("Daily Tsumego", gDailyPath),
	}, " · ") + "\n\n"
}

func renderCupList(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(md.H1("Tengen Cup — On-Chain Go Tournaments"))
	res.Write("> *Free-entry Round-Robin and Swiss Go tournaments coordinated on-chain.*\n\n")
	res.Write(renderNav())

	res.Write("<gno-columns>\n")
	res.Write(md.H3("How Cups Work"))
	res.Write("- **1. Register:** Create or join any open Cup below (3 to 16 players, zero fees).\n")
	res.Write("- **2. Pairings:** Round-Robin builds a balanced full schedule; Swiss pairs opponents round-by-round.\n")
	res.Write("- **3. Play on Tengen:** Click **Start Match** on your pairing row to open a correspondence game on Tengen, then link and record the finished game ID.\n")
	res.Write("- **4. Standings:** Match points and SOS (Sum of Opponents' Scores) update live on-chain.\n\n")
	res.Write("<gno-columns-sep>\n")
	res.Write(md.H3("Create a Tournament"))
	form := mdform.New("exec", "CreateCup")
	form.Input("name", "placeholder", "Autumn 9x9 Open", "required", "true")
	form.Select("format", "round-robin", "description", "Pairing format", "selected", "true")
	form.Select("format", "swiss")
	form.Select("size", "9", "description", "Board size", "selected", "true")
	form.Select("size", "13")
	form.Select("size", "19")
	form.Input("komiTenths", "type", "number", "value", "75", "description", "Komi in tenths (75 = 7.5)")
	form.Input("maxPlayers", "type", "number", "value", "8", "description", "Max players (3–16)")
	form.Input("daysPerMove", "type", "number", "value", "3", "description", "Correspondence clock (days/move)")
	res.Write(form.String() + "\n")
	res.Write("</gno-columns>\n\n")

	res.Write(md.HorizontalRule())
	res.Write(md.H2("Tournaments"))
	if cups.Size() == 0 {
		res.Write("_No tournaments created yet._\n")
		return
	}

	res.Write("| Cup | Format | Board | Clock | Players | Status | Action |\n")
	res.Write("|---|---|---|---|---|---|---|\n")
	cups.ReverseIterate("", "", func(_ string, val any) bool {
		t := val.(*Tournament)
		idStr := strconv.FormatUint(uint64(t.ID), 10)
		action := md.Link("View Bracket", gRealmPath+":cup/"+idStr)
		if t.Status == StatusRegistration && len(t.Players) < t.MaxPlayers {
			action = md.Link("Join", RealmLink.Call("JoinCup", "cupID", idStr)) + " · " + action
		}
		res.Write("| " + md.Link("#"+idStr+" "+sanitize.InlineText(t.Name), gRealmPath+":cup/"+idStr) +
			" | " + t.Format +
			" | " + strconv.Itoa(t.Size) + "x" + strconv.Itoa(t.Size) + " (" + goban.FormatTenths(t.KomiTenths) + ")" +
			" | " + strconv.FormatInt(t.DaysPerMove, 10) + "d/move" +
			" | " + strconv.Itoa(len(t.Players)) + "/" + strconv.Itoa(t.MaxPlayers) +
			" | " + t.Status +
			" | " + action + " |\n")
		return false
	})
}

func renderCupDetail(res *mux.ResponseWriter, req *mux.Request) {
	idStr := req.GetVar("id")
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil || id == 0 {
		res.Write(md.H1("Invalid Cup ID"))
		res.Write(md.Link("Back to Cups", gRealmPath))
		return
	}
	t, ok := getCup(id)
	if !ok {
		res.Write(md.H1("Tournament Not Found"))
		res.Write("Cup #" + sanitize.InlineText(idStr) + " does not exist. " + md.Link("Back to Cups", gRealmPath))
		return
	}

	res.Write(md.H1(sanitize.InlineText(t.Name) + " (Cup #" + idStr + ")"))
	res.Write(renderNav())

	res.Write("**Organizer:** " + playerLink(t.Creator) +
		" · **Format:** " + t.Format +
		" · **Board:** " + strconv.Itoa(t.Size) + "x" + strconv.Itoa(t.Size) +
		" · **Komi:** " + goban.FormatTenths(t.KomiTenths) +
		" · **Clock:** " + strconv.FormatInt(t.DaysPerMove, 10) + "d/move" +
		" · **Status:** " + t.Status + "\n\n")

	if t.Champion != "" {
		res.Write("> **Champion:** " + playerLink(t.Champion) + "\n\n")
	}

	if t.Status == StatusRegistration {
		res.Write(gnoButton(RealmLink.Call("JoinCup", "cupID", idStr), "Join Tournament", "note") + " ")
		if len(t.Players) >= 3 {
			res.Write(gnoButton(RealmLink.Call("StartCup", "cupID", idStr), "Start Tournament & Pair", "success"))
		}
		res.Write("\n\n")
	}

	// Standings table.
	res.Write(md.H2("Standings (" + strconv.Itoa(len(t.Players)) + "/" + strconv.Itoa(t.MaxPlayers) + " players)"))
	ranked := sortedStandings(t)
	res.Write("| Rank | Player | Points | W-L-D | Byes | SOS |\n")
	res.Write("|---|---|---|---|---|---|\n")
	for idx, entry := range ranked {
		st := entry.Standing
		res.Write("| #" + strconv.Itoa(idx+1) +
			" | " + playerLink(st.Player) +
			" | **" + formatPoints(st.PointsX2) + "**" +
			" | " + strconv.Itoa(st.Wins) + "-" + strconv.Itoa(st.Losses) + "-" + strconv.Itoa(st.Draws) +
			" | " + strconv.Itoa(st.Byes) +
			" | " + formatPoints(entry.SOS) + " |\n")
	}
	res.Write("\n")

	if t.Status == StatusRegistration {
		return
	}

	// Rounds and pairings.
	res.Write(md.H2("Rounds (" + strconv.Itoa(t.CurrentRound) + "/" + strconv.Itoa(t.TotalRounds) + ")"))
	for rIdx, matches := range t.Rounds {
		rNum := rIdx + 1
		rStr := strconv.Itoa(rNum)
		res.Write(md.H3("Round " + rStr))
		res.Write("| Board | Black | White | Game | Result / Action |\n")
		res.Write("|---|---|---|---|---|\n")
		for _, m := range matches {
			mStr := strconv.Itoa(m.Index)
			if m.IsBye {
				res.Write("| " + strconv.Itoa(m.Index+1) + " | " + playerLink(m.Black) + " | _BYE_ | — | BYE (+1) |\n")
				continue
			}

			gameCol := "_Not started_"
			actionCol := ""
			if m.GameID > 0 {
				gStr := strconv.FormatUint(m.GameID, 10)
				gameCol = md.Link("#"+gStr, gTengenPath+":game/"+gStr)
			}

			if m.Finished {
				actionCol = "**" + sanitize.InlineText(m.Result) + "**"
			} else if m.GameID == 0 {
				startURL := tengen.RealmLink.Call(
					"CreateCorrespondenceChallenge",
					"size", strconv.Itoa(t.Size),
					"komiTenths", strconv.Itoa(t.KomiTenths),
					"colorPref", "black",
					"opponent", m.White.String(),
					"daysPerMove", strconv.FormatInt(t.DaysPerMove, 10),
				)
				actionCol = md.Link("Start Match (Black)", startURL) + " · Link game below"
			} else {
				recURL := RealmLink.Call("RecordMatchResult", "cupID", idStr, "round", rStr, "matchIdx", mStr)
				actionCol = md.Link("Record Result", recURL)
			}

			res.Write("| " + strconv.Itoa(m.Index+1) +
				" | " + playerLink(m.Black) +
				" | " + playerLink(m.White) +
				" | " + gameCol +
				" | " + actionCol + " |\n")
		}
		res.Write("\n")
	}

	if t.Status == StatusInProgress {
		res.Write(md.H3("Link a Started Tengen Game"))
		linkForm := mdform.New("exec", "LinkMatch")
		linkForm.Input("cupID", "value", idStr, "readonly", "true")
		linkForm.Input("round", "type", "number", "value", strconv.Itoa(t.CurrentRound), "description", "Round number")
		linkForm.Input("matchIdx", "type", "number", "value", "0", "description", "Match index (0-based)")
		linkForm.Input("gameID", "type", "number", "placeholder", "Tengen Game ID", "required", "true")
		res.Write(linkForm.String() + "\n")
	}
}
