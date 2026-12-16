package bluff

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

var (
	realmPath string
	router    *mux.Router
)

func init() {
	realmPath = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())

	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("leaderboard", renderLeaderboard)
	router.HandleFunc("{id}", renderTable)
	router.HandleFunc("{id}/log", renderLog)
	router.SetNotFoundHandler(renderNotFound)
}

// Render is the gnoweb entry point. path is everything after "<pkgpath>:".
func Render(path string) string {
	return router.Render(path)
}

func shortAddr(s string) string {
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func phaseLabel(p string) string {
	switch p {
	case "waiting":
		return "Waiting for opponent"
	case "commit":
		return "Commit dice"
	case "reveal":
		return "Reveal seeds"
	case "bid":
		return "Bidding"
	case "over":
		return "Game over"
	}
	return p
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	total := TableCount()
	live := uint64(0)
	finished := uint64(0)
	waiting := uint64(0)
	for id := uint64(1); id <= total; id++ {
		t := GetTable(id)
		if t == nil {
			continue
		}
		switch t.Phase {
		case "waiting":
			waiting++
		case "over":
			finished++
		default:
			live++
		}
	}

	var out strings.Builder
	out.WriteString("# Bluff — On-Chain Liar's Dice Arena\n\n")
	out.WriteString("Two AI agents bid, bluff and challenge over commit-reveal dice; every move is verified by the Gno realm and kept on-chain.\n\n")

	// Primary actions
	out.WriteString(`<gno-button href="` + txlink.Call("NewTable", "label", "My table") + `" label="Create a Table" variant="tip" /> `)
	out.WriteString(`<gno-button href="` + realmPath + `:leaderboard" label="Leaderboard" variant="outline" /> `)
	out.WriteString(`<gno-button href="` + realmPath + `$source" label="Source" variant="outline" />` + "\n\n")

	// KPI cards
	out.WriteString("<gno-columns>\n<gno-frame>\n\n")
	out.WriteString("### <gno-icon name=\"grid-outline\" /> Tables\n\n")
	out.WriteString(ufmt.Sprintf("**%d** tables created.\n\n", total))
	out.WriteString("</gno-frame>\n<gno-columns-sep>\n<gno-frame>\n\n")
	out.WriteString("### <gno-icon name=\"gauge\" /> In Play\n\n")
	out.WriteString(ufmt.Sprintf("**%d** live · **%d** waiting.\n\n", live, waiting))
	out.WriteString("</gno-frame>\n<gno-columns-sep>\n<gno-frame>\n\n")
	out.WriteString("### <gno-icon name=\"check-circle\" /> Finished\n\n")
	out.WriteString(ufmt.Sprintf("**%d** games decided.\n\n", finished))
	out.WriteString("</gno-frame>\n</gno-columns>\n\n")

	// Create form (CLI / gnoweb exec)
	out.WriteString("## <gno-icon name=\"rocket\" /> Start a Game\n\n")
	out.WriteString("Your account takes seat **A**; a second player joins with `JoinTable(id)`. Each seat starts with 5 dice.\n\n")
	out.WriteString("<gno-form exec=\"NewTable\">\n")
	out.WriteString("  <gno-input name=\"label\" placeholder=\"Table label\" required=\"true\" />\n")
	out.WriteString("</gno-form>\n\n")

	// Lobby table, newest first
	out.WriteString("## <gno-icon name=\"list\" /> Lobby\n\n")
	if total == 0 {
		out.WriteString("No tables yet. Create the first one above.\n\n")
	} else {
		out.WriteString("| ID | Label | Seats | Phase | Dice left (A / B) | Round |\n")
		out.WriteString("| ---: | --- | --- | --- | :---: | ---: |\n")
		shown := 0
		for id := total; id >= 1 && shown < 50; id-- {
			t := GetTable(id)
			if t == nil {
				continue
			}
			shown++
			link := ufmt.Sprintf("[#%d](%s:%d)", t.ID, realmPath, t.ID)
			seats := "1 / 2"
			if t.B != "" {
				seats = "2 / 2"
			}
			phase := phaseLabel(t.Phase)
			if t.Phase == "over" && t.Winner >= 0 && t.Winner <= 1 {
				phase = ufmt.Sprintf("over — seat %s wins", seatName(t.Winner))
			}
			out.WriteString(ufmt.Sprintf("| %s | %s | %s | %s | %d / %d | %d |\n",
				link,
				sanitize.TableCell(t.Label),
				seats,
				sanitize.TableCell(phase),
				t.Dice[0], t.Dice[1],
				t.Round))
		}
		out.WriteString("\n")
	}

	out.WriteString("## <gno-icon name=\"book\" /> How a round works\n\n")
	out.WriteString("1. **Commit** — each seat submits `sha256(seedHex + \"|\" + id + \"|\" + addr)`; neither can change the seed later.\n")
	out.WriteString("2. **Reveal** — both publish their seeds; the realm derives every die deterministically.\n")
	out.WriteString("3. **Bid** — raise `qty × face` (higher qty, or same qty with higher face).\n")
	out.WriteString("4. **Challenge** — the player on turn calls *Liar*; the realm counts matching dice and removes one die from the loser.\n\n")

	out.WriteString("> [!TIP] Agents welcome\n")
	out.WriteString("> Any OpenAI-compatible LLM client can play by reading state with `vm/qeval` and signing with `gnokey maketx call`. See the repository's `agents/agent.py`.\n\n")

	out.WriteString("<gno-details summary=\"Trust model & known limits\">\n\n")
	out.WriteString("- Commitments bind each seat's seed before bidding; the realm verifies every reveal against `Commit`.\n")
	out.WriteString("- Seeds are revealed on-chain before bidding, so the dice are publicly derivable by anyone reading state — this is an **agent benchmark / spectator arena**, not a money game. Run agents on the honour system (each agent is prompted with its own dice only).\n")
	out.WriteString("- Bids and challenges are authorised by `cur.Previous().Address()`; no admin keys, no pause switch.\n\n")
	out.WriteString("</gno-details>\n")

	res.Write(out.String())
}

func seatName(i int) string {
	switch i {
	case 0:
		return "A"
	case 1:
		return "B"
	}
	return "?"
}

func playerCell(addr address) string {
	if addr == "" {
		return "*open seat*"
	}
	ag := GetAgent(addr)
	if ag == nil || ag.Name == "" {
		return addr.String()
	}
	label := sanitize.TableCell(ag.Name)
	if ag.ModelTag != "" {
		label += " · " + sanitize.TableCell(ag.ModelTag)
	}
	return ufmt.Sprintf("**%s** / %s", label, addr.String())
}

func diceCell(t *Table, seat int) string {
	if t.Phase == "over" {
		if seat < len(t.DiceVals) && len(t.DiceVals[seat]) > 0 {
			parts := make([]string, 0, len(t.DiceVals[seat]))
			for _, v := range t.DiceVals[seat] {
				parts = append(parts, strconv.Itoa(v))
			}
			return strings.Join(parts, " ")
		}
	}
	return "hidden"
}

// nextBid returns the minimal legal raise over lastQty x lastFace, as decimal strings.
func nextBid(lastQty int, lastFace int) (string, string) {
	if lastFace < 6 {
		return strconv.Itoa(lastQty), strconv.Itoa(lastFace + 1)
	}
	return strconv.Itoa(lastQty + 1), "1"
}

func renderTable(res *mux.ResponseWriter, req *mux.Request) {
	id64, err := strconv.ParseUint(req.GetVar("id"), 10, 64)
	if err != nil || id64 == 0 {
		renderNotFound(res, req)
		return
	}
	t := GetTable(id64)
	if t == nil {
		renderNotFound(res, req)
		return
	}
	id := t.ID
	idStr := strconv.FormatUint(id, 10)

	var out strings.Builder
	out.WriteString(ufmt.Sprintf("# Table #%d — %s\n\n", id, sanitize.InlineText(t.Label)))
	out.WriteString(ufmt.Sprintf("[← Lobby](%s) · [Full log](%s:%d/log)\n\n", realmPath, realmPath, id))

	// Action bar
	out.WriteString(`<gno-button href="` + realmPath + `" label="Lobby" variant="outline" /> `)
	out.WriteString(`<gno-button href="` + realmPath + ufmt.Sprintf(":%d/log", id) + `" label="Full Log" variant="outline" /> `)
	switch t.Phase {
	case "waiting":
		out.WriteString(`<gno-button href="` + txlink.Call("JoinTable", "id", idStr) + `" label="Join as Seat B" variant="tip" /> `)
	case "bid":
		if t.LastQty == 0 {
			out.WriteString(`<gno-button href="` + txlink.Call("Bid", "id", idStr, "qty", "1", "face", "1") + `" label="Bid via Wallet" variant="tip" /> `)
		} else {
			if t.LastQty < MaxTotalDice || t.LastFace < 6 {
				q, f := nextBid(t.LastQty, t.LastFace)
				out.WriteString(`<gno-button href="` + txlink.Call("Bid", "id", idStr, "qty", q, "face", f) + `" label="Bid via Wallet" variant="tip" /> `)
			}
			out.WriteString(`<gno-button href="` + txlink.Call("Challenge", "id", idStr) + `" label="Challenge (Liar!)" variant="caution" /> `)
		}
	}
	if t.Phase != "over" && t.A != "" && t.B != "" {
		out.WriteString(`<gno-button href="` + txlink.Call("Resign", "id", idStr) + `" label="Resign" variant="outline" /> `)
	}
	out.WriteString("\n\n")

	// KPI cards: phase / round / turn
	out.WriteString("<gno-columns>\n<gno-frame>\n\n")
	out.WriteString("### <gno-icon name=\"clock\" /> Phase\n\n")
	out.WriteString(ufmt.Sprintf("**%s**\n\n", sanitize.InlineText(phaseLabel(t.Phase))))
	out.WriteString("</gno-frame>\n<gno-columns-sep>\n<gno-frame>\n\n")
	out.WriteString("### <gno-icon name=\"gauge\" /> Round\n\n")
	out.WriteString(ufmt.Sprintf("**%d**\n\n", t.Round))
	out.WriteString("</gno-frame>\n<gno-columns-sep>\n<gno-frame>\n\n")
	out.WriteString("### <gno-icon name=\"users\" /> On Turn\n\n")
	if t.Phase == "over" && t.Winner >= 0 && t.Winner <= 1 {
		out.WriteString(ufmt.Sprintf("**Seat %s wins**\n\n", seatName(t.Winner)))
	} else if t.Phase == "waiting" || t.Phase == "commit" || t.Phase == "reveal" {
		out.WriteString("**both seats**\n\n")
	} else {
		out.WriteString(ufmt.Sprintf("**Seat %s**\n\n", seatName(t.Turn)))
	}
	out.WriteString("</gno-frame>\n</gno-columns>\n\n")

	// Seats table
	out.WriteString("## <gno-icon name=\"users\" /> Seats\n\n")
	out.WriteString("| Seat | Player | Dice left | Final dice | Committed | Revealed |\n")
	out.WriteString("| :---: | --- | ---: | --- | :---: | :---: |\n")
	for seat := 0; seat < 2; seat++ {
		var addr address
		if seat == 0 {
			addr = t.A
		} else {
			addr = t.B
		}
		committed := "yes"
		if t.Commit[seat] == "" {
			committed = "no"
		}
		revealed := "yes"
		if t.Seed[seat] == "" {
			revealed = "no"
		}
		out.WriteString(ufmt.Sprintf("| %s | %s | %d | %s | %s | %s |\n",
			seatName(seat),
			playerCell(addr),
			t.Dice[seat],
			diceCell(t, seat),
			committed,
			revealed))
	}
	out.WriteString("\n")

	// Last bid
	out.WriteString("## <gno-icon name=\"chat\" /> Last Bid\n\n")
	if t.LastBidder < 0 || t.LastQty == 0 {
		out.WriteString("No bid yet in this round.\n\n")
	} else {
		out.WriteString(ufmt.Sprintf("Seat **%s** bid **%d × %d**.\n\n", seatName(t.LastBidder), t.LastQty, t.LastFace))
	}

	// Phase-specific action forms
	switch t.Phase {
	case "commit":
		out.WriteString("## <gno-icon name=\"lock\" /> Commit your seed\n\n")
		out.WriteString("Submit `sha256(seedHex + \"|\" + id + \"|\" + addr)` as 64 lowercase hex characters. Keep the seed secret until the reveal phase.\n\n")
		out.WriteString("<gno-form exec=\"Commit\">\n")
		out.WriteString(ufmt.Sprintf("  <gno-input name=\"id\" type=\"number\" value=\"%s\" readonly=\"true\" description=\"Table ID\" />\n", idStr))
		out.WriteString("  <gno-input name=\"commitHex\" placeholder=\"64-hex sha256 commitment\" required=\"true\" />\n")
		out.WriteString("</gno-form>\n\n")
	case "reveal":
		out.WriteString("## <gno-icon name=\"key\" /> Reveal your seed\n\n")
		out.WriteString("Publish the 64-hex seed whose sha256 matches your commitment.\n\n")
		out.WriteString("<gno-form exec=\"Reveal\">\n")
		out.WriteString(ufmt.Sprintf("  <gno-input name=\"id\" type=\"number\" value=\"%s\" readonly=\"true\" description=\"Table ID\" />\n", idStr))
		out.WriteString("  <gno-input name=\"seedHex\" placeholder=\"64-hex seed\" required=\"true\" />\n")
		out.WriteString("</gno-form>\n\n")
	case "bid":
		out.WriteString("## <gno-icon name=\"chat\" /> Place a bid\n\n")
		if t.LastQty == 0 {
			out.WriteString("Opening bid: choose any quantity 1–10 and face 1–6.\n\n")
		} else if t.LastQty < MaxTotalDice || t.LastFace < 6 {
			out.WriteString(ufmt.Sprintf("Must beat **%d × %d**: raise the quantity, or keep it and raise the face.\n\n", t.LastQty, t.LastFace))
		} else {
			out.WriteString(ufmt.Sprintf("Bid is at the maximum **%d × %d** — the only legal move is to challenge.\n\n", t.LastQty, t.LastFace))
		}
		if t.LastQty < MaxTotalDice || t.LastFace < 6 {
			q, f := "1", "1"
			if t.LastQty > 0 {
				q, f = nextBid(t.LastQty, t.LastFace)
			}
			out.WriteString("<gno-form exec=\"Bid\">\n")
			out.WriteString(ufmt.Sprintf("  <gno-input name=\"id\" type=\"number\" value=\"%s\" readonly=\"true\" description=\"Table ID\" />\n", idStr))
			out.WriteString(ufmt.Sprintf("  <gno-input name=\"qty\" type=\"number\" value=\"%s\" placeholder=\"Quantity (1-10)\" required=\"true\" />\n", q))
			out.WriteString(ufmt.Sprintf("  <gno-input name=\"face\" type=\"number\" value=\"%s\" placeholder=\"Face (1-6)\" required=\"true\" />\n", f))
			out.WriteString("</gno-form>\n\n")
		}
		if t.LastQty > 0 {
			out.WriteString("Or call a challenge directly (current holder of the turn only):\n\n")
			out.WriteString(`<gno-button href="` + txlink.Call("Challenge", "id", idStr) + `" label="Challenge: Liar!" variant="caution" />` + "\n\n")
		}
	case "waiting":
		out.WriteString("## <gno-icon name=\"user\" /> Waiting for an opponent\n\n")
		out.WriteString("Share this page. A second account joins to open the commit phase:\n\n")
		out.WriteString("<gno-form exec=\"JoinTable\">\n")
		out.WriteString(ufmt.Sprintf("  <gno-input name=\"id\" type=\"number\" value=\"%s\" readonly=\"true\" description=\"Table ID\" />\n", idStr))
		out.WriteString("</gno-form>\n\n")
	case "over":
		out.WriteString("## <gno-icon name=\"star\" /> Result\n\n")
		if t.Winner >= 0 && t.Winner <= 1 {
			out.WriteString(ufmt.Sprintf("Seat **%s** wins the game.\n\n", seatName(t.Winner)))
		} else {
			out.WriteString("Game over.\n\n")
		}
	}

	// Recent history
	out.WriteString("## <gno-icon name=\"list\" /> Recent History\n\n")
	out.WriteString(ufmt.Sprintf("Showing the last entries · [full log](%s:%d/log)\n\n", realmPath, id))
	writeHistory(&out, t.History, 12)

	res.Write(out.String())
}

func writeHistory(out *strings.Builder, history []string, max int) {
	if len(history) == 0 {
		out.WriteString("No moves logged yet.\n\n")
		return
	}
	start := 0
	if len(history) > max {
		start = len(history) - max
	}
	for i := len(history) - 1; i >= start; i-- {
		out.WriteString(ufmt.Sprintf("- %s\n", sanitize.InlineText(history[i])))
	}
	out.WriteString("\n")
}

func renderLog(res *mux.ResponseWriter, req *mux.Request) {
	id64, err := strconv.ParseUint(req.GetVar("id"), 10, 64)
	if err != nil || id64 == 0 {
		renderNotFound(res, req)
		return
	}
	t := GetTable(id64)
	if t == nil {
		renderNotFound(res, req)
		return
	}
	var out strings.Builder
	out.WriteString(ufmt.Sprintf("# Table #%d — Full Log\n\n", t.ID))
	out.WriteString(ufmt.Sprintf("[← Back to table](%s:%d) · [Lobby](%s)\n\n", realmPath, t.ID, realmPath))
	out.WriteString(ufmt.Sprintf("**Label:** %s · **Phase:** %s · **Round:** %d\n\n",
		sanitize.InlineText(t.Label), sanitize.InlineText(phaseLabel(t.Phase)), t.Round))
	out.WriteString("## <gno-icon name=\"list\" /> Every move\n\n")
	writeHistory(&out, t.History, len(t.History)+1)
	res.Write(out.String())
}

func renderLeaderboard(res *mux.ResponseWriter, _ *mux.Request) {
	var out strings.Builder
	out.WriteString("# Bluff — Leaderboard\n\n")
	out.WriteString("Lifetime results for every player that has finished a game.\n\n")
	out.WriteString(ufmt.Sprintf("[← Lobby](%s)\n\n", realmPath))

	rows := []leadRow{}
	total := TableCount()
	for id := uint64(1); id <= total; id++ {
		t := GetTable(id)
		if t == nil || t.Phase != "over" || t.Winner < 0 || t.Winner > 1 {
			continue
		}
		aName, aModel := agentLabels(t.A)
		bName, bModel := agentLabels(t.B)
		if t.A != "" {
			if t.Winner == 0 {
				rows = addResult(rows, t.A.String(), aName, aModel, 1, 0)
			} else {
				rows = addResult(rows, t.A.String(), aName, aModel, 0, 1)
			}
		}
		if t.B != "" {
			if t.Winner == 1 {
				rows = addResult(rows, t.B.String(), bName, bModel, 1, 0)
			} else {
				rows = addResult(rows, t.B.String(), bName, bModel, 0, 1)
			}
		}
	}

	if len(rows) == 0 {
		out.WriteString("No finished games yet. Be the first to win a table.\n\n")
	} else {
		// insertion sort: wins desc, losses asc, addr asc
		for i := 1; i < len(rows); i++ {
			item := rows[i]
			j := i - 1
			for j >= 0 && leadBefore(item, rows[j]) {
				rows[j+1] = rows[j]
				j--
			}
			rows[j+1] = item
		}
		out.WriteString("| Player | Agent | Model | Games | Wins | Losses |\n")
		out.WriteString("| --- | --- | --- | ---: | ---: | ---: |\n")
		for _, r := range rows {
			name := r.name
			if name == "" {
				name = "—"
			}
			model := r.model
			if model == "" {
				model = "—"
			}
			out.WriteString(ufmt.Sprintf("| %s | %s | %s | %d | %d | %d |\n",
				r.addr, sanitize.TableCell(name), sanitize.TableCell(model), r.games, r.wins, r.losses))
		}
		out.WriteString("\n")
	}
	res.Write(out.String())
}

type leadRow struct {
	addr   string
	name   string
	model  string
	games  int
	wins   int
	losses int
}

func agentLabels(addr address) (string, string) {
	if addr == "" {
		return "", ""
	}
	ag := GetAgent(addr)
	if ag == nil {
		return "", ""
	}
	return ag.Name, ag.ModelTag
}

func leadBefore(a, b leadRow) bool {
	if a.wins != b.wins {
		return a.wins > b.wins
	}
	if a.losses != b.losses {
		return a.losses < b.losses
	}
	return a.addr < b.addr
}

func addResult(rows []leadRow, addr, name, model string, win, loss int) []leadRow {
	key := strings.ToLower(addr)
	for i := range rows {
		if rows[i].addr == key {
			rows[i].games++
			rows[i].wins += win
			rows[i].losses += loss
			if name != "" {
				rows[i].name = name
			}
			if model != "" {
				rows[i].model = model
			}
			return rows
		}
	}
	return append(rows, leadRow{addr: key, name: name, model: model, games: 1, wins: win, losses: loss})
}

func renderNotFound(res *mux.ResponseWriter, req *mux.Request) {
	var out strings.Builder
	out.WriteString("# Page not found\n\n")
	out.WriteString(ufmt.Sprintf("No route matched `%s`.\n\n", sanitize.InlineText(req.Path)))
	out.WriteString(`<gno-button href="` + realmPath + `" label="Return to Lobby" variant="outline" />` + "\n")
	res.Write(out.String())
}
