package onewrongstep

import (
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
)

// Render serves the realm page in gnoweb:
//
//	""               home: how to play, actions, stats, leaderboard, recent runs
//	"game/<id>"      one run: the bridge, the path taken, the seeds to verify it
//	"player/<addr>"  a player's stats and runs
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "game/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "game/"))
		if err != nil {
			return "# Not found\n\nBad game id."
		}
		v := games.Get(padID(id))
		if v == nil {
			return "# Not found\n\nNo game " + strconv.Itoa(id) + "."
		}
		return renderGame(v.(*Game))
	case strings.HasPrefix(path, "player/"):
		return renderPlayer(strings.TrimPrefix(path, "player/"))
	}
	return "# Not found\n\n[Back to the bridge](" + realmLink + ")"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# One Wrong Step\n\n")
	b.WriteString("_A trap bridge on Gno.land. Nine rows, five tiles each, and every row hides traps. Cash out whenever you like, or risk it for a bigger multiplier. One wrong step and the run is over._\n\n")

	b.WriteString("## Play from this page\n\n")
	b.WriteString("1. [**Start a run**](" + txlink.Call("Start") + "): pick any client seed (letters, digits, `_`, `-`). It is mixed into your board so nobody can pre-pick it.\n")
	b.WriteString("2. Step on a tile of the next row: ")
	for c := 0; c < Cols; c++ {
		if c > 0 {
			b.WriteString(" · ")
		}
		b.WriteString("[tile " + strconv.Itoa(c+1) + "](" + txlink.Call("Step", "col", strconv.Itoa(c)) + ")")
	}
	b.WriteString("\n3. Wait a few seconds for the resolver to reveal the row, then refresh. Your run is linked under **Recent runs**.\n")
	b.WriteString("4. [**Cash out**](" + txlink.Call("CashOut") + ") after any safe row, or keep going. Stuck for " + strconv.FormatInt(TimeoutBlocks, 10) + " blocks? [Claim timeout](" + txlink.Call("ClaimTimeout") + ") and the step counts as safe. Want to start over? [Forfeit](" + txlink.Call("Forfeit") + ").\n\n")

	b.WriteString("| Rows | Trap odds per tile | Multiplier after the row |\n|---|---|---|\n")
	for r := 1; r <= Rows; r++ {
		odds := "50%"
		if r <= EasyRows {
			odds = "25%"
		}
		b.WriteString("| " + strconv.Itoa(r) + " | " + odds + " | " + fmtMult(MultiplierAfter(r)) + " |\n")
	}
	b.WriteString("\nA row never has five traps. A cashed-out run scores the multiplier × 100 in points (1.29× = 129).\n\n")

	b.WriteString("## Stats\n\n")
	b.WriteString("Runs: **" + strconv.Itoa(gameCount) + "** · Players: **" + strconv.Itoa(players.Size()) +
		"** · Points paid: **" + strconv.FormatInt(totalPoints, 10) + "** · Decks ready: **" + strconv.Itoa(DecksAvailable()) +
		"** · Steps waiting: **" + strconv.Itoa(pending.Size()) + "**\n\n")

	b.WriteString("## Leaderboard\n\n")
	top := topPlayers(10)
	if len(top) == 0 {
		b.WriteString("_No runs yet. Be the first on the bridge._\n\n")
	} else {
		b.WriteString("| # | Player | Points | Best | Furthest row | Runs |\n|---|---|---|---|---|---|\n")
		for i, st := range top {
			b.WriteString("| " + strconv.Itoa(i+1) + " | " + playerLink(st.Player) + " | " + strconv.FormatInt(st.Points, 10) +
				" | " + fmtMult(st.BestBps) + " | " + strconv.Itoa(st.BestRow) + " | " + strconv.Itoa(st.Runs) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Recent runs\n\n")
	if gameCount == 0 {
		b.WriteString("_Nothing yet._\n\n")
	} else {
		b.WriteString("| Run | Player | Path | Result |\n|---|---|---|---|\n")
		n := 0
		games.ReverseIterate("", "", func(_ string, v any) bool {
			g := v.(*Game)
			b.WriteString("| [#" + strconv.Itoa(g.ID) + "](" + realmLink + ":game/" + strconv.Itoa(g.ID) + ") | " +
				playerLink(g.Player) + " | " + pathSummary(g) + " | " + resultText(g) + " |\n")
			n++
			return n >= 15
		})
		b.WriteString("\n")
	}

	b.WriteString("## Why you can trust the board\n\n")
	b.WriteString("Before any run exists, the house commits `C = sha256(s1)` for a secret hash chain `s9 → s8 → … → s1` (each link is the sha256 of the next). ")
	b.WriteString("Runs take decks in order, so the house can't choose who gets which. For each step the house reveals the next link; the realm checks `sha256(s_k) == s_(k-1)` and derives the row from it, your client seed, the run id and the row number. ")
	b.WriteString("Revealing a link tells nothing about the next one. When the run ends, the full chain is published and every row can be recomputed. ")
	b.WriteString("The operator can see your board while you play, but can't change it, and if it stalls you can claim the step.\n")
	return b.String()
}

func renderGame(g *Game) string {
	var b strings.Builder
	b.WriteString("# Run #" + strconv.Itoa(g.ID) + "\n\n")
	b.WriteString("Player " + playerLink(g.Player) + " · " + resultText(g) + " · rows cleared: **" + strconv.Itoa(g.Row) + "**")
	if g.Status != StatusActive {
		b.WriteString(" · points: **" + strconv.FormatInt(g.Points, 10) + "**")
	}
	b.WriteString("\n\n")

	b.WriteString("| Row | Tiles | Multiplier |\n|---|---|---|\n")
	for r := Rows - 1; r >= 0; r-- {
		b.WriteString("| " + strconv.Itoa(r+1) + " | " + rowCells(g, r) + " | " + fmtMult(MultiplierAfter(r+1)) + " |\n")
	}
	b.WriteString("\n🟩 your safe step · 💥 your fatal step · ⏳ waiting for reveal · 🟨 counted safe after a timeout · 🔥 trap · ⬜ safe · ▫️ not revealed yet\n\n")

	if g.Status == StatusActive {
		b.WriteString("**Your move:** ")
		if g.Pending {
			b.WriteString("waiting for the resolver. Refresh in a few seconds.\n\n")
		} else {
			for c := 0; c < Cols; c++ {
				b.WriteString("[tile " + strconv.Itoa(c+1) + "](" + txlink.Call("Step", "col", strconv.Itoa(c)) + ") · ")
			}
			if g.Row > 0 {
				b.WriteString("[cash out at " + fmtMult(g.MultiplierBps) + "](" + txlink.Call("CashOut") + ")")
			}
			b.WriteString("\n\n")
		}
	}

	b.WriteString("## Verify\n\n")
	b.WriteString("- Commitment `C`: `" + hex.EncodeToString(g.Commitment) + "`\n")
	b.WriteString("- Client seed: `" + g.ClientSeed + "`\n")
	for i, s := range g.Seeds {
		b.WriteString("- s" + strconv.Itoa(i+1) + ": `" + hex.EncodeToString(s) + "` → row " + strconv.Itoa(i+1) + " mask " + maskBits(g.Masks[i]) + "\n")
	}
	if len(g.Seeds) < Rows {
		b.WriteString("- Rows " + strconv.Itoa(len(g.Seeds)+1) + "–" + strconv.Itoa(Rows) + ": published by the house after the run ends.\n")
	}
	b.WriteString("\nCheck: `sha256(s1) == C`, `sha256(s_k) == s_(k-1)`, and each mask is `RowMask(s_k, clientSeed, " + strconv.Itoa(g.ID) + ", k-1)` (see `rules.gno`).\n\n")
	b.WriteString("[Back to the bridge](" + realmLink + ")\n")
	return b.String()
}

func renderPlayer(addr string) string {
	v := players.Get(addr)
	if v == nil {
		return "# Player\n\nNo runs for `" + sanitize(addr) + "` yet.\n\n[Back to the bridge](" + realmLink + ")"
	}
	st := v.(*Stats)
	var b strings.Builder
	b.WriteString("# Player " + shortAddr(st.Player) + "\n\n")
	b.WriteString("`" + st.Player.String() + "`\n\n")
	b.WriteString("Points **" + strconv.FormatInt(st.Points, 10) + "** · best " + fmtMult(st.BestBps) + " · furthest row " +
		strconv.Itoa(st.BestRow) + " · runs " + strconv.Itoa(st.Runs) + " (" + strconv.Itoa(st.Wins) + " cleared, " +
		strconv.Itoa(st.Cashouts) + " cashed out, " + strconv.Itoa(st.Losses) + " lost)\n\n")
	b.WriteString("| Run | Path | Result |\n|---|---|---|\n")
	n := 0
	games.ReverseIterate("", "", func(_ string, v any) bool {
		g := v.(*Game)
		if g.Player == st.Player {
			b.WriteString("| [#" + strconv.Itoa(g.ID) + "](" + realmLink + ":game/" + strconv.Itoa(g.ID) + ") | " + pathSummary(g) + " | " + resultText(g) + " |\n")
			n++
		}
		return n >= 25
	})
	b.WriteString("\n[Back to the bridge](" + realmLink + ")\n")
	return b.String()
}

// ---------- JSON views for the resolver bot and the 3D frontend (vm/qeval) ----------

// GameJSON returns one game, or "null".
func GameJSON(id int) string {
	v := games.Get(padID(id))
	if v == nil {
		return "null"
	}
	return gameJSON(v.(*Game))
}

// PendingJSON lists steps waiting for a reveal: [{"id","row","col","commitment","height"}].
func PendingJSON() string {
	var parts []string
	pending.Iterate("", "", func(_ string, v any) bool {
		g := v.(*Game)
		parts = append(parts, `{"id":`+strconv.Itoa(g.ID)+`,"row":`+strconv.Itoa(g.Row)+`,"col":`+strconv.Itoa(g.PendingCol)+
			`,"known":`+strconv.Itoa(len(g.Seeds))+`,"commitment":"`+hex.EncodeToString(g.Commitment)+`","height":`+strconv.FormatInt(g.PendingHeight, 10)+`}`)
		return len(parts) >= 100
	})
	return "[" + strings.Join(parts, ",") + "]"
}

// UnpublishedJSON lists ended games whose full board isn't public yet: [{"id","known","commitment"}].
func UnpublishedJSON() string {
	var parts []string
	unpublished.Iterate("", "", func(_ string, v any) bool {
		g := v.(*Game)
		parts = append(parts, `{"id":`+strconv.Itoa(g.ID)+`,"known":`+strconv.Itoa(len(g.Seeds))+`,"commitment":"`+hex.EncodeToString(g.Commitment)+`"}`)
		return len(parts) >= 100
	})
	return "[" + strings.Join(parts, ",") + "]"
}

// StatsJSON returns a player's stats, or "null".
func StatsJSON(addr string) string {
	v := players.Get(addr)
	if v == nil {
		return "null"
	}
	st := v.(*Stats)
	return `{"player":"` + st.Player.String() + `","runs":` + strconv.Itoa(st.Runs) + `,"wins":` + strconv.Itoa(st.Wins) +
		`,"cashouts":` + strconv.Itoa(st.Cashouts) + `,"losses":` + strconv.Itoa(st.Losses) + `,"points":` + strconv.FormatInt(st.Points, 10) +
		`,"bestBps":` + strconv.FormatInt(st.BestBps, 10) + `,"bestRow":` + strconv.Itoa(st.BestRow) + `}`
}

func gameJSON(g *Game) string {
	seeds := make([]string, len(g.Seeds))
	for i, s := range g.Seeds {
		seeds[i] = `"` + hex.EncodeToString(s) + `"`
	}
	masks := make([]string, len(g.Masks))
	for i, m := range g.Masks {
		masks[i] = strconv.Itoa(int(m))
	}
	path := make([]string, len(g.Path))
	for i, c := range g.Path {
		path[i] = strconv.Itoa(c)
	}
	return `{"id":` + strconv.Itoa(g.ID) + `,"player":"` + g.Player.String() + `","status":"` + g.Status.String() +
		`","row":` + strconv.Itoa(g.Row) + `,"pending":` + strconv.FormatBool(g.Pending) + `,"pendingCol":` + strconv.Itoa(g.PendingCol) +
		`,"pendingHeight":` + strconv.FormatInt(g.PendingHeight, 10) + `,"multiplierBps":` + strconv.FormatInt(g.MultiplierBps, 10) +
		`,"points":` + strconv.FormatInt(g.Points, 10) + `,"clientSeed":"` + g.ClientSeed + `","commitment":"` + hex.EncodeToString(g.Commitment) +
		`","seeds":[` + strings.Join(seeds, ",") + `],"masks":[` + strings.Join(masks, ",") + `],"path":[` + strings.Join(path, ",") +
		`],"startHeight":` + strconv.FormatInt(g.StartHeight, 10) + `,"endHeight":` + strconv.FormatInt(g.EndHeight, 10) + `}`
}

// ---------- formatting helpers ----------

func rowCells(g *Game, r int) string {
	cells := ""
	stepped := r < len(g.Path)
	for c := 0; c < Cols; c++ {
		chosen := stepped && g.Path[r] == c
		cell := "▫️"
		switch {
		case r < len(g.Masks):
			trap := IsTrap(g.Masks[r], c)
			switch {
			case chosen && trap:
				cell = "💥"
			case chosen:
				cell = "🟩"
			case trap:
				cell = "🔥"
			default:
				cell = "⬜"
			}
		case chosen && g.Pending && r == len(g.Path)-1:
			cell = "⏳"
		case chosen:
			cell = "🟨" // timeout: counted safe, never revealed
		}
		cells += cell
	}
	return cells
}

func pathSummary(g *Game) string {
	s := ""
	for r := range g.Path {
		switch {
		case r < len(g.Masks) && IsTrap(g.Masks[r], g.Path[r]):
			s += "💥"
		case r < len(g.Masks):
			s += "🟩"
		case g.Pending && r == len(g.Path)-1:
			s += "⏳"
		default:
			s += "🟨"
		}
	}
	if s == "" {
		s = "—"
	}
	return s
}

func resultText(g *Game) string {
	switch g.Status {
	case StatusActive:
		return "on the bridge at " + fmtMult(g.MultiplierBps)
	case StatusLost:
		return "💀 one wrong step on row " + strconv.Itoa(g.Row+1)
	case StatusCashedOut:
		return "💰 cashed out at " + fmtMult(g.MultiplierBps)
	case StatusWon:
		return "🏆 crossed the bridge at " + fmtMult(g.MultiplierBps)
	case StatusTimedOut:
		return "⌛ timeout claimed at " + fmtMult(g.MultiplierBps)
	case StatusForfeited:
		return "🏳️ forfeited"
	}
	return ""
}

// fmtMult formats basis points as "1.29×".
func fmtMult(bps int64) string {
	frac := (bps % BPS) / 100
	fs := strconv.FormatInt(frac, 10)
	if frac < 10 {
		fs = "0" + fs
	}
	return strconv.FormatInt(bps/BPS, 10) + "." + fs + "×"
}

func maskBits(m uint8) string {
	s := ""
	for c := 0; c < Cols; c++ {
		if IsTrap(m, c) {
			s += "1"
		} else {
			s += "0"
		}
	}
	return "`" + s + "` (tile 1→5)"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func playerLink(a address) string {
	return "[" + shortAddr(a) + "](" + realmLink + ":player/" + a.String() + ")"
}

// sanitize keeps only bech32-ish characters so user input can't inject Markdown.
func sanitize(s string) string {
	out := ""
	for i := 0; i < len(s) && i < 64; i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') {
			out += string(c)
		}
	}
	return out
}

// topPlayers returns up to n players by points (ties: best multiplier).
func topPlayers(n int) []*Stats {
	var top []*Stats
	players.Iterate("", "", func(_ string, v any) bool {
		st := v.(*Stats)
		i := len(top)
		for i > 0 && better(st, top[i-1]) {
			i--
		}
		if i < n {
			top = append(top, nil)
			copy(top[i+1:], top[i:])
			top[i] = st
			if len(top) > n {
				top = top[:n]
			}
		}
		return false
	})
	return top
}

func better(a, b *Stats) bool {
	if a.Points != b.Points {
		return a.Points > b.Points
	}
	return a.BestBps > b.BestBps
}
