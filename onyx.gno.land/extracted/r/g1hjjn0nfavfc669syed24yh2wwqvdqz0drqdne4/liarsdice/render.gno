package liarsdice

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

var faceGlyph = []string{"", "⚀", "⚁", "⚂", "⚃", "⚄", "⚅"}

// Render shows the tavern in gnoweb.
//
//	""          -> tavern home: open tables, games in progress, leaderboard
//	"game/<id>" -> one table
func Render(path string) string {
	if strings.HasPrefix(path, "game/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "game/"))
		if err != nil {
			return "# Not found\n\nInvalid game id.\n"
		}
		g := getGame(id)
		if g == nil {
			return "# Not found\n\nNo game with this id.\n"
		}
		return renderGame(g)
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🎲 Liar's Dice — Gnome Tavern\n\n")
	b.WriteString("Hidden dice on a public blockchain. Every player commits to a secret, dice are derived from it, ")
	b.WriteString("and nobody can see or change anyone else's roll until someone shouts **liar!**\n\n")
	b.WriteString("**How to play:** bid how many dice of a face you think are on the *whole* table (ones are wild). ")
	b.WriteString("Each bid must raise the quantity, or keep it and raise the face. Doubt the last bid? Call **liar**: ")
	b.WriteString("all dice are revealed and whoever was wrong loses a die. Last gnome with dice takes the pot.\n\n")
	b.WriteString("[Open a new table](" + txURL("NewGame", "name", "Gnome table", "maxPlayers", "4", "startDice", "5", "timeoutSec", "300") + ")\n\n")

	var lobby, running, done []*Game
	scanned := 0
	games.ReverseIterate("", "", func(_ string, v any) bool {
		scanned++
		g := v.(*Game)
		switch g.Phase {
		case PhaseLobby:
			lobby = append(lobby, g)
		case PhaseCommit, PhaseBidding, PhaseReveal:
			running = append(running, g)
		case PhaseFinished:
			if len(done) < 10 {
				done = append(done, g)
			}
		}
		// Only the most recent tables are listed, so Render stays cheap.
		return scanned >= maxScan || (len(lobby) >= 20 && len(running) >= 20 && len(done) >= 10)
	})

	b.WriteString("## Open tables\n\n")
	if len(lobby) == 0 {
		b.WriteString("_No open table. Start one!_\n\n")
	} else {
		b.WriteString("| Table | Players | Dice | Stake | |\n|---|---|---|---|---|\n")
		for _, g := range lobby {
			b.WriteString("| [#" + strconv.Itoa(g.ID) + " " + g.Name + "](" + realmURL() + ":game/" + strconv.Itoa(g.ID) + ") | " +
				strconv.Itoa(len(g.Players)) + "/" + strconv.Itoa(g.MaxPlayers) + " | " +
				strconv.Itoa(g.StartDice) + " | " + fmtStake(g.Stake) + " | " +
				"[Join](" + joinURL(g) + ") |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Games in progress\n\n")
	if len(running) == 0 {
		b.WriteString("_None right now._\n\n")
	} else {
		for _, g := range running {
			b.WriteString("- [#" + strconv.Itoa(g.ID) + " " + g.Name + "](" + realmURL() + ":game/" + strconv.Itoa(g.ID) + ") — round " +
				strconv.Itoa(g.Round) + ", " + g.Phase.String() + ", " + strconv.Itoa(g.aliveCount()) + " gnomes left, pot " + fmtStake(g.Pot) + "\n")
		}
		b.WriteString("\n")
	}

	if len(done) > 0 {
		b.WriteString("## Recent results\n\n")
		for _, g := range done {
			w := "nobody"
			if g.Winner >= 0 {
				w = shortAddr(g.Players[g.Winner].Addr)
			}
			b.WriteString("- [#" + strconv.Itoa(g.ID) + " " + g.Name + "](" + realmURL() + ":game/" + strconv.Itoa(g.ID) + ") — won by `" + w + "` after " + strconv.Itoa(g.TotalRounds) + " rounds\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## 🏆 Leaderboard\n\n")
	top := topPlayers(10)
	if len(top) == 0 {
		b.WriteString("_No finished game yet._\n")
	} else {
		b.WriteString("| # | Gnome | Wins | Played | Liars caught | Caught lying |\n|---|---|---|---|---|---|\n")
		for i, s := range top {
			b.WriteString("| " + strconv.Itoa(i+1) + " | `" + shortAddr(s.Addr) + "` | " + strconv.Itoa(s.Wins) + " | " +
				strconv.Itoa(s.Played) + " | " + strconv.Itoa(s.CaughtLiars) + " | " + strconv.Itoa(s.Caught) + " |\n")
		}
	}
	return b.String()
}

func renderGame(g *Game) string {
	var b strings.Builder
	id := strconv.Itoa(g.ID)
	b.WriteString("# 🎲 Table #" + id + " — " + g.Name + "\n\n")
	b.WriteString("[← Back to the tavern](" + realmURL() + ")\n\n")
	b.WriteString("**Phase:** " + g.Phase.String())
	if g.Round > 0 {
		b.WriteString(" · **Round:** " + strconv.Itoa(g.Round))
	}
	b.WriteString(" · **Stake:** " + fmtStake(g.Stake) + " · **Pot:** " + fmtStake(g.Pot) +
		" · **Turn timeout:** " + strconv.FormatInt(g.TimeoutSec, 10) + "s\n\n")

	b.WriteString("| Seat | Gnome | Dice | Status |\n|---|---|---|---|\n")
	for i, p := range g.Players {
		status := ""
		switch {
		case p.Eliminated && p.Forfeited:
			status = "💤 removed"
		case p.Eliminated:
			status = "☠️ out"
		case g.Phase == PhaseFinished && i == g.Winner:
			status = "👑 winner"
		case g.Phase == PhaseCommit:
			if p.Commit != "" {
				status = "✅ committed"
			} else {
				status = "⏳ committing"
			}
		case g.Phase == PhaseBidding && i == g.Turn:
			status = "🎯 to play"
		case g.Phase == PhaseReveal:
			if p.Revealed {
				status = "👁 revealed"
			} else {
				status = "⏳ revealing"
			}
		}
		dice := strings.Repeat("🎲", p.Dice)
		if dice == "" {
			dice = "—"
		}
		b.WriteString("| " + strconv.Itoa(i) + " | `" + shortAddr(p.Addr) + "` | " + dice + " | " + status + " |\n")
	}
	b.WriteString("\n")

	switch g.Phase {
	case PhaseLobby:
		b.WriteString("Waiting for players (" + strconv.Itoa(len(g.Players)) + "/" + strconv.Itoa(g.MaxPlayers) + ").\n\n")
		b.WriteString("[Join](" + joinURL(g) + ") · [Start](" + txURL("Start", "id", id) + ") · [Leave](" + txURL("Leave", "id", id) + ") · [Cancel](" + txURL("Cancel", "id", id) + ")\n\n")
	case PhaseCommit:
		b.WriteString("Every gnome locks in a secret for this round. Use the web app, it handles secrets for you.\n\n")
	case PhaseBidding:
		if n := len(g.Bids); n > 0 {
			last := g.Bids[n-1]
			b.WriteString("**Current bid:** " + strconv.Itoa(last.Qty) + " × " + faceGlyph[last.Face] + " (" + strconv.Itoa(last.Face) + ") by `" + shortAddr(g.Players[last.Seat].Addr) + "`\n\n")
		} else {
			b.WriteString("**No bid yet.** `" + shortAddr(g.Players[g.Turn].Addr) + "` opens.\n\n")
		}
		b.WriteString("Dice on the table: " + strconv.Itoa(g.diceInPlay()) + ". Seed: `" + g.Seed[:16] + "…`\n\n")
		b.WriteString("[Bid](" + txURL("Bid", "id", id, "qty", "", "face", "") + ") · [Call liar!](" + txURL("Challenge", "id", id) + ")\n\n")
	case PhaseReveal:
		last := g.Bids[len(g.Bids)-1]
		b.WriteString("`" + shortAddr(g.Players[g.Challenger].Addr) + "` called **liar** on " + strconv.Itoa(last.Qty) + " × " + faceGlyph[last.Face] + ". Waiting for every gnome to reveal.\n\n")
	case PhaseFinished:
		if g.Winner >= 0 {
			b.WriteString("## 👑 `" + shortAddr(g.Players[g.Winner].Addr) + "` wins")
			if g.Stake > 0 {
				b.WriteString(" the pot")
			}
			b.WriteString("!\n\n")
		} else {
			b.WriteString("## Nobody wins, stakes refunded.\n\n")
		}
	case PhaseCancelled:
		b.WriteString("This table was cancelled, stakes refunded.\n\n")
	}
	if g.Phase == PhaseCommit || g.Phase == PhaseBidding || g.Phase == PhaseReveal {
		b.WriteString("Deadline (unix): " + strconv.FormatInt(g.Deadline, 10) + ". Once it has passed, anyone can [remove the stalling players](" + txURL("Timeout", "id", id) + ").\n\n")
	}

	if g.Phase == PhaseBidding && len(g.Bids) > 0 {
		b.WriteString("### Bids this round\n\n")
		for _, bd := range g.Bids {
			b.WriteString("- `" + shortAddr(g.Players[bd.Seat].Addr) + "`: " + strconv.Itoa(bd.Qty) + " × " + faceGlyph[bd.Face] + "\n")
		}
		b.WriteString("\n")
	}

	if len(g.History) > 0 {
		b.WriteString("### Round history\n\n")
		start := 0
		if len(g.History) > 15 {
			start = len(g.History) - 15
		}
		for i := len(g.History) - 1; i >= start; i-- {
			o := g.History[i]
			b.WriteString("**Round " + strconv.Itoa(o.Round) + "** — ")
			switch o.Kind {
			case "challenge":
				verdict := "the bid was true"
				if o.Loser == o.Bid.Seat {
					verdict = "**it was a lie!**"
				}
				b.WriteString("`" + shortAddr(g.Players[o.Challenger].Addr) + "` challenged " + strconv.Itoa(o.Bid.Qty) + " × " + faceGlyph[o.Bid.Face] +
					" from `" + shortAddr(g.Players[o.Bid.Seat].Addr) + "`: " + strconv.Itoa(o.Count) + " found, " + verdict +
					" `" + shortAddr(g.Players[o.Loser].Addr) + "` loses a die.\n\n")
				for k, s := range o.Seats {
					b.WriteString("- `" + shortAddr(g.Players[s].Addr) + "`: " + glyphs(o.Faces[k]) + "\n")
				}
				b.WriteString("\n")
			default:
				b.WriteString(o.Kind + ": ")
				for k, s := range o.Out {
					if k > 0 {
						b.WriteString(", ")
					}
					b.WriteString("`" + shortAddr(g.Players[s].Addr) + "`")
				}
				b.WriteString(" removed.\n\n")
			}
		}
	}
	return b.String()
}

func glyphs(faces []int) string {
	var parts []string
	for _, f := range faces {
		parts = append(parts, faceGlyph[f])
	}
	return strings.Join(parts, " ")
}

func fmtStake(u int64) string {
	if u == 0 {
		return "free"
	}
	whole := u / 1_000_000
	frac := u % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac+1_000_000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// txURL builds a gnoweb transaction link ("$help&func=...") for this realm.
// Only fixed, realm-generated values are used as arguments.
func txURL(fn string, kv ...string) string {
	u := realmURL() + "$help&func=" + fn
	for i := 0; i+1 < len(kv); i += 2 {
		u += "&" + kv[i] + "=" + strings.ReplaceAll(kv[i+1], " ", "+")
	}
	return u
}

// pkgPath is this realm's package path, captured once at deployment.
var pkgPath string

func init() {
	pkgPath = unsafe.CurrentRealm().PkgPath()
}

// realmURL is this realm's gnoweb path, e.g. "/r/tavern/liarsdice".
func realmURL() string {
	return strings.TrimPrefix(pkgPath, runtime.ChainDomain())
}

func joinURL(g *Game) string {
	u := txURL("Join", "id", strconv.Itoa(g.ID))
	if g.Stake > 0 {
		u += "&.send=" + strconv.FormatInt(g.Stake, 10) + denom
	}
	return u
}

func topPlayers(n int) []*Stats {
	var all []*Stats
	stats.Iterate("", "", func(_ string, v any) bool {
		all = append(all, v.(*Stats))
		return false
	})
	// insertion sort: wins desc, then played asc
	for i := 1; i < len(all); i++ {
		for j := i; j > 0 && better(all[j], all[j-1]); j-- {
			all[j], all[j-1] = all[j-1], all[j]
		}
	}
	if len(all) > n {
		all = all[:n]
	}
	return all
}

func better(a, b *Stats) bool {
	if a.Wins != b.Wins {
		return a.Wins > b.Wins
	}
	if a.CaughtLiars != b.CaughtLiars {
		return a.CaughtLiars > b.CaughtLiars
	}
	return a.Played < b.Played
}
