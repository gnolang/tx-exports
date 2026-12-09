package kibitz

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g194pvmjj3saxcp675ucp2atq0t9ls8djsuuantz/kibitz/svg"
)

const realmLink = "/r/g194pvmjj3saxcp675ucp2atq0t9ls8djsuuantz/kibitz"

// Render serves the gnoweb UI:
//
//	""            landing: games, Humans vs Machines, how it works
//	game/{id}     board, current market with odds, recent markets
//	market/{id}   outcomes, bettors, resolution, dispute
//	leaderboard   P&L table
//	audit         privileged actions log
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 2 && parts[0] == "game":
		if id, err := strconv.Atoi(parts[1]); err == nil && games.Has(key(id)) {
			return renderGame(getGame(id))
		}
	case len(parts) == 2 && parts[0] == "market":
		if id, err := strconv.Atoi(parts[1]); err == nil && markets.Has(key(id)) {
			return renderMarket(getMarket(id))
		}
	case path == "leaderboard":
		return renderLeaderboard()
	case path == "audit":
		return renderAudit()
	}
	return "# Not found\n\n[Back to Kibitz](" + realmLink + ")\n"
}

func nav() string {
	return "[Home](" + realmLink + ") · [Leaderboard](" + realmLink + ":leaderboard) · [Audit log](" + realmLink + ":audit)\n\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Kibitz: call the next move\n\n")
	b.WriteString("Every move of a top-level chess game is a tiny prediction market. While the player thinks, " +
		"bet testnet GNOT on their next move. Two AI agents (Stockfish and an LLM) bet on every market too, " +
		"so you are always playing **against the machines**.\n\n")
	b.WriteString(nav())

	b.WriteString("## Humans vs Machines\n\n")
	b.WriteString(scoreTable())

	b.WriteString("\n## Games\n\n")
	if games.Size() == 0 {
		b.WriteString("No games yet.\n")
	} else {
		b.WriteString("| Game | Mode | Ply | Status | Betting now |\n| --- | --- | --- | --- | --- |\n")
		n := 0
		games.ReverseIterate("", "", func(_ string, v any) bool {
			g := v.(*Game)
			status := g.Status
			if g.Result != "" {
				status += " " + g.Result
			}
			bet := "-"
			if g.OpenMarket != 0 {
				m := getMarket(g.OpenMarket)
				if open, left := bettingOpen(m); open {
					bet = "[" + moveLabel(m.Ply) + " · " + strconv.FormatInt(left, 10) + "s left](" + realmLink + ":game/" + itoa(g.ID) + ")"
				}
			}
			b.WriteString("| [" + g.Label + "](" + realmLink + ":game/" + itoa(g.ID) + ") | " + g.Mode + " | " +
				itoa(g.Ply) + " | " + status + " | " + bet + " |\n")
			n++
			return n >= 20
		})
	}

	b.WriteString("\n## How it works\n\n")
	b.WriteString("1. For each move, a market opens with the engine's **top 3 candidate moves** plus **Other**.\n")
	b.WriteString("2. Betting is open for a short window (" + strconv.FormatInt(params.BetWindowSec, 10) + "s by default). " +
		"Stakes from " + gnot(params.MinBet) + " to " + gnot(params.MaxBet) + ".\n")
	b.WriteString("3. The relayer reports the real move. The realm **checks it is legal on-chain** with a full chess engine.\n")
	b.WriteString("4. If the move is reported before betting closed, the market is **voided and refunded** " +
		"(nobody can bet after seeing the move on a faster feed).\n")
	b.WriteString("5. After a " + strconv.FormatInt(params.DisputeWindowSec, 10) + "s dispute window anyone can resolve; " +
		"winners split the whole pool pro rata (parimutuel, " + strconv.FormatInt(params.FeeBps/100, 10) + "% fee) and claim.\n\n")
	b.WriteString("Rounding dust kept in the realm: " + gnot(totalDust) + " · Forfeited dispute bonds: " + gnot(forfeitedBonds))
	if paused {
		b.WriteString(" · **PAUSED by admin**")
	}
	b.WriteString("\n")
	return b.String()
}

func scoreTable() string {
	row := func(name string, s Score) string {
		return "| " + name + " | " + itoa(s.Markets) + " | " + itoa(s.Wins) + " | " + pct(int64(s.Wins), int64(s.Markets)) +
			" | " + gnot(s.Staked) + " | " + gnot(s.PnL) + " |\n"
	}
	return "| Side | Markets played | Called the move | Hit rate | Staked | P&L |\n| --- | --- | --- | --- | --- | --- |\n" +
		row("Humans", humans) + row("Machines", machines)
}

func renderGame(g *Game) string {
	var b strings.Builder
	b.WriteString("# " + g.Label + "\n\n")
	b.WriteString(nav())
	b.WriteString("**" + g.White + "** (white) vs **" + g.Black + "** (black) · " + g.Mode + " · ")
	if g.Status == GameFinished {
		b.WriteString("finished " + g.Result)
	} else {
		b.WriteString("live")
	}
	b.WriteString("\n\n")
	b.WriteString(svg.Image("board after ply "+itoa(g.Ply), svg.Board(g.FEN, g.LastUCI, 44)) + "\n\n")
	if g.Ply > 0 {
		b.WriteString("Last move: **" + moveLabel(g.Ply) + " " + g.LastSAN + "** · ply " + itoa(g.Ply) + "\n\n")
	} else {
		b.WriteString("Starting position.\n\n")
	}
	b.WriteString("`" + g.FEN + "`\n\n")

	if g.OpenMarket != 0 {
		b.WriteString(currentMarket(getMarket(g.OpenMarket)))
	} else if g.Status == GameLive {
		if g.Ply+1 < g.StartPly {
			b.WriteString("_Opening moves: markets start at ply " + itoa(g.StartPly) + "._\n\n")
		} else {
			b.WriteString("_Waiting for the next market._\n\n")
		}
	}

	if len(g.Markets) > 0 {
		b.WriteString("## Recent markets\n\n| Move | Market | Real move | Winner | Pool | Status |\n| --- | --- | --- | --- | --- | --- |\n")
		for i := len(g.Markets) - 1; i >= 0 && i >= len(g.Markets)-12; i-- {
			m := getMarket(g.Markets[i])
			winner := "-"
			if m.Winner >= 0 {
				winner = m.outcomes()[m.Winner].SAN
			}
			real := m.ReportedSAN
			if real == "" {
				real = "-"
			}
			b.WriteString("| " + moveLabel(m.Ply) + " | [#" + itoa(m.ID) + "](" + realmLink + ":market/" + itoa(m.ID) + ") | " +
				real + " | " + winner + " | " + gnot(m.book().Total()) + " | " + statusText(m) + " |\n")
		}
	}
	return b.String()
}

func currentMarket(m *Market) string {
	var b strings.Builder
	side := "White"
	if !m.WhiteToMove {
		side = "Black"
	}
	b.WriteString("## Call the next move: " + moveLabel(m.Ply) + " (" + side + " to move)\n\n")
	if open, left := bettingOpen(m); open {
		b.WriteString("**Betting open, " + strconv.FormatInt(left, 10) + "s left** · pool " + gnot(m.book().Total()) + "\n\n")
	} else {
		b.WriteString("**Betting closed**, waiting for the move · pool " + gnot(m.book().Total()) + "\n\n")
	}
	b.WriteString(svg.Image("odds", svg.Bars(bars(m), 420)) + "\n\n")
	b.WriteString("| # | Move | Pool | Odds | |\n| --- | --- | --- | --- | --- |\n")
	open, _ := bettingOpen(m)
	for i, o := range m.outcomes() {
		action := "-"
		if open {
			action = "[Bet](" + realmLink + "$help&func=Bet&marketID=" + itoa(m.ID) + "&outcome=" + itoa(i) + ")"
		}
		b.WriteString("| " + itoa(i) + " | " + o.SAN + " | " + gnot(m.book().Stake(i)) + " | " + odds(m, i) + " | " + action + " |\n")
	}
	b.WriteString("\nBet from gnoweb: open a **Bet** link, attach ugnot (`-send 1000000ugnot` = 1 GNOT) and sign. " +
		"[Market details](" + realmLink + ":market/" + itoa(m.ID) + ")\n\n")
	return b.String()
}

func renderMarket(m *Market) string {
	var b strings.Builder
	g := getGame(m.GameID)
	b.WriteString("# Market #" + itoa(m.ID) + ": " + moveLabel(m.Ply) + "\n\n")
	b.WriteString(nav())
	b.WriteString("[" + g.Label + "](" + realmLink + ":game/" + itoa(g.ID) + ") · ply " + itoa(m.Ply) + " · **" + statusText(m) + "**\n\n")
	b.WriteString(svg.Image("position", svg.Board(m.FEN, "", 36)) + "\n\n")
	b.WriteString(svg.Image("odds", svg.Bars(bars(m), 420)) + "\n\n")
	b.WriteString("| # | Move | UCI | Pool | Share | Payout per 1 GNOT |\n| --- | --- | --- | --- | --- | --- |\n")
	for i, o := range m.outcomes() {
		uci := o.UCI
		if uci == "" {
			uci = "any other"
		}
		b.WriteString("| " + itoa(i) + " | " + o.SAN + " | " + uci + " | " + gnot(m.book().Stake(i)) + " | " +
			pct(m.book().Stake(i), m.book().Total()) + " | " + odds(m, i) + " |\n")
	}
	b.WriteString("\n- Opened " + clock(m.OpenedAt) + " (block " + i64(m.OpenedHeight) + "), betting closed " + clock(m.CloseAt) + "\n")
	if m.ReportedAt > 0 {
		b.WriteString("- Reported move **" + m.ReportedSAN + "** (" + m.ReportedUCI + ") at " + clock(m.ReportedAt) +
			"; dispute window until " + clock(m.DisputeUntil) + "\n")
	}
	if d := m.Dispute; d != nil {
		state := "awaiting admin decision"
		if d.Decided && d.Upheld {
			state = "upheld"
		} else if d.Decided {
			state = "rejected, bond forfeited"
		}
		b.WriteString("- Dispute by `" + d.By.String() + "`: real move was " + d.UCI + " (bond " + gnot(d.Bond) + ", " + state + ")\n")
	}
	if m.Status == StatusVoided {
		b.WriteString("- Voided: " + m.VoidReason + ". Every stake is refundable with Claim.\n")
	}
	if m.Status == StatusResolved {
		if m.Refund {
			b.WriteString("- Nobody backed the winner: every stake is refunded.\n")
		}
		b.WriteString("- Distributed " + gnot(m.Distributed) + ", claimed " + gnot(m.Paid) + ", rounding dust " + gnot(m.Dust) + "\n")
	}
	if m.Status == StatusResolved || m.Status == StatusVoided {
		b.WriteString("\n[Claim your payout](" + realmLink + "$help&func=Claim&marketID=" + itoa(m.ID) + ")\n")
	}

	b.WriteString("\n## Bettors\n\n")
	if len(m.Stakes) == 0 {
		b.WriteString("No bets.\n")
		return b.String()
	}
	b.WriteString("| Bettor | Stakes | Payout | Note |\n| --- | --- | --- | --- |\n")
	for i := range m.Stakes {
		st := &m.Stakes[i]
		a := st.Bettor
		var picks []string
		for i, v := range st.Amounts {
			if v > 0 {
				picks = append(picks, m.outcomes()[i].SAN+" "+gnot(v))
			}
		}
		payout := "-"
		if m.Status == StatusResolved || m.Status == StatusVoided {
			payout = gnot(st.Payout)
			if st.Claimed {
				payout += " (claimed)"
			}
		}
		b.WriteString("| " + who(a) + " | " + strings.Join(picks, ", ") + " | " + payout + " | " + st.Note + " |\n")
	}
	return b.String()
}

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("# Leaderboard\n\n")
	b.WriteString(nav())
	b.WriteString("## Humans vs Machines\n\n" + scoreTable() + "\n")
	var ps []*Player
	players.Iterate("", "", func(_ string, v any) bool {
		ps = append(ps, v.(*Player))
		return false
	})
	// insertion sort by P&L (descending); player counts are small
	for i := 1; i < len(ps); i++ {
		for j := i; j > 0 && ps[j].PnL > ps[j-1].PnL; j-- {
			ps[j], ps[j-1] = ps[j-1], ps[j]
		}
	}
	b.WriteString("## Players (realized P&L)\n\n| # | Player | Bets | Called it | Staked | P&L |\n| --- | --- | --- | --- | --- | --- |\n")
	for i, p := range ps {
		if i >= 100 {
			break
		}
		b.WriteString("| " + itoa(i+1) + " | " + who(p.Addr) + " | " + itoa(p.Bets) + " | " + itoa(p.Wins) + " | " +
			gnot(p.Staked) + " | " + gnot(p.PnL) + " |\n")
	}
	b.WriteString("\nSet your name: [SetName](" + realmLink + "$help&func=SetName)\n")
	return b.String()
}

func renderAudit() string {
	var b strings.Builder
	b.WriteString("# Audit log\n\n")
	b.WriteString(nav())
	b.WriteString("Admin: `" + admin.String() + "` · Relayer: `" + relayer.String() + "`\n\n")
	b.WriteString("| # | Time (UTC) | Actor | Action |\n| --- | --- | --- | --- |\n")
	n := 0
	audit.ReverseIterate("", "", func(k string, v any) bool {
		parts := strings.SplitN(v.(string), "|", 3)
		ts, _ := strconv.ParseInt(parts[0], 10, 64)
		seq, _ := strconv.Atoi(k)
		b.WriteString("| " + itoa(seq) + " | " + time.Unix(ts, 0).UTC().Format("2006-01-02 15:04:05") + " | " +
			short(parts[1]) + " | " + parts[2] + " |\n")
		n++
		return n >= 100
	})
	return b.String()
}

// ---- formatting helpers ----------------------------------------------------

func bettingOpen(m *Market) (bool, int64) {
	left := m.CloseAt - time.Now().Unix()
	return m.Status == StatusOpen && left > 0, left
}

func statusText(m *Market) string {
	if m.Status == StatusOpen {
		if open, _ := bettingOpen(m); !open {
			return "locked"
		}
	}
	return m.Status
}

// moveLabel turns a ply into chess move numbering: ply 1 -> "1.", ply 2 -> "1...".
func moveLabel(ply int) string {
	n := (ply + 1) / 2
	if ply%2 == 1 {
		return itoa(n) + "."
	}
	return itoa(n) + "..."
}

func bars(m *Market) []svg.Bar {
	out := make([]svg.Bar, len(m.outcomes()))
	for i, o := range m.outcomes() {
		out[i] = svg.Bar{
			Label:     o.SAN,
			Bps:       m.book().ShareBps(i),
			Caption:   pct(m.book().Stake(i), m.book().Total()) + " · " + gnot(m.book().Stake(i)),
			Highlight: m.Winner == i,
		}
	}
	return out
}

// odds shows the current payout per 1 GNOT if outcome i wins (no fee/dust).
func odds(m *Market, i int) string {
	s := m.book().Stake(i)
	if s == 0 {
		return "-"
	}
	x100 := m.book().Total() * 100 / s
	return "x" + itoa(int(x100/100)) + "." + pad2(x100%100)
}

func pct(part, whole int64) string {
	if whole == 0 {
		return "0%"
	}
	x10 := part * 1000 / whole
	return itoa(int(x10/10)) + "." + itoa(int(x10%10)) + "%"
}

func pad2(v int64) string {
	if v < 10 {
		return "0" + i64(v)
	}
	return i64(v)
}

func clock(ts int64) string { return time.Unix(ts, 0).UTC().Format("15:04:05") + " UTC" }

func short(a string) string {
	if len(a) > 14 {
		return "`" + a[:8] + "…" + a[len(a)-4:] + "`"
	}
	return "`" + a + "`"
}

func who(a address) string {
	p := getPlayerView(a)
	name := short(a.String())
	if p.Name != "" {
		name = p.Name + " " + name
	}
	if p.Agent {
		name = "🤖 " + name
	}
	return name
}
