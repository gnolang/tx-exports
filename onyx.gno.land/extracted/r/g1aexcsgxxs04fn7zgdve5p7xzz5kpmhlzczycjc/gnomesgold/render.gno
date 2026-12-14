package gnomesgold

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// selfPath is this realm's gnoweb path, used for links between pages.
const selfPath = "/r/g1aexcsgxxs04fn7zgdve5p7xzz5kpmhlzczycjc/gnomesgold"

// Render serves the realm's pages on gnoweb:
//
//	""            the tavern yard: open hunts, recent settlements, totals
//	"hunt/<id>"   one hunt: the 5x5 grid, pot, digs, deadlines
//	"rules"       how the game works and why the host cannot cheat
//	"leaderboard" finders and hosts by winnings
func Render(path string) string {
	path = strings.Trim(strings.TrimSpace(path), "/")
	switch {
	case path == "":
		return renderHome()
	case path == "rules":
		return renderRules()
	case path == "leaderboard":
		return renderLeaderboard()
	case strings.HasPrefix(path, "hunt/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "hunt/"))
		if err != nil || id < 1 || id > len(hunts) {
			return "# Gnome's Gold\n\nNo such hunt. [Back to the yard](" + selfPath + ")\n"
		}
		return renderHunt(hunts[id-1])
	}
	return "# Gnome's Gold\n\nUnknown page. [Back to the yard](" + selfPath + ")\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# ⛏️ Gnome's Gold\n\n")
	b.WriteString("**Treasure-dig hunts under the Gnome Tavern.** A host buries gold in one cell of a 5×5 grid, " +
		"publishes only a hash of where it is, and locks the prize in escrow. Diggers pay to claim cells. " +
		"When the host reveals, whoever dug the treasure cell takes the whole pot — and if the host never " +
		"reveals, the diggers split it instead. The host cannot move the gold, and silence does not pay.\n\n")
	b.WriteString("[How it works](" + selfPath + ":rules) · [Leaderboard](" + selfPath + ":leaderboard)\n\n")
	b.WriteString("Hunts created: **" + strconv.Itoa(len(hunts)) + "** · in escrow now: **" +
		formatGNOT(totalEscrow) + "** · paid out so far: **" + formatGNOT(totalPaid) + "**\n\n")

	now := time.Now().Unix()
	// Bound the scan so Render gas stays flat as hunts accumulate:
	// only the newest 200 hunts are considered for the home page.
	scanFrom := len(hunts) - 200
	if scanFrom < 0 {
		scanFrom = 0
	}
	open := 0
	for i := len(hunts) - 1; i >= scanFrom && open < 30; i-- {
		h := hunts[i]
		if h.Status != StatusOpen && h.Status != StatusClosed {
			continue
		}
		if open == 0 {
			b.WriteString("## Live hunts\n\n| hunt | host | pot | dig fee | cells dug | status | ends |\n|---|---|---|---|---|---|---|\n")
		}
		open++
		b.WriteString("| [#" + strconv.Itoa(h.ID) + " " + sanitize.InlineText(h.Title) + "](" + selfPath + ":hunt/" + strconv.Itoa(h.ID) + ") | " +
			shortAddr(h.Host) + " | " + formatGNOT(PotOf(h.ID)) + " | " + formatGNOT(h.DigFee) + " | " +
			strconv.Itoa(len(h.Digs)) + "/25 | " + statusName(h.Status) + " | " + timeLeft(h.Deadline, now) + " |\n")
	}
	if open == 0 {
		b.WriteString("## Live hunts\n\nNo live hunts right now. Bury the first gold — see [how it works](" + selfPath + ":rules).\n")
	}

	settled := 0
	for i := len(hunts) - 1; i >= scanFrom && settled < 10; i-- {
		h := hunts[i]
		if h.Status == StatusOpen || h.Status == StatusClosed {
			continue
		}
		if settled == 0 {
			b.WriteString("\n## Recently settled\n\n| hunt | result | pot paid |\n|---|---|---|\n")
		}
		settled++
		result := statusName(h.Status)
		if h.Status == StatusWon {
			result += " by " + shortAddr(h.Winner)
		}
		b.WriteString("| [#" + strconv.Itoa(h.ID) + " " + sanitize.InlineText(h.Title) + "](" + selfPath + ":hunt/" + strconv.Itoa(h.ID) + ") | " +
			result + " | " + formatGNOT(h.PotPaid) + " |\n")
	}
	return b.String()
}

func renderHunt(h *Hunt) string {
	var b strings.Builder
	now := time.Now().Unix()
	b.WriteString("# Hunt #" + strconv.Itoa(h.ID) + ": " + sanitize.InlineText(h.Title) + "\n\n")
	if h.Clue != "" {
		b.WriteString("> Clue: " + sanitize.InlineText(h.Clue) + "\n\n")
	}
	b.WriteString("- Host: `" + h.Host.String() + "`\n")
	b.WriteString("- Status: **" + statusName(h.Status) + "**\n")
	b.WriteString("- Pot: **" + formatGNOT(PotOf(h.ID)) + "** (seed " + formatGNOT(h.Seed) +
		" + " + strconv.Itoa(len(h.Digs)) + " digs × " + formatGNOT(h.DigFee) + ")\n")
	b.WriteString("- Digging deadline: " + timeLeft(h.Deadline, now) + "\n")
	if h.Status == StatusClosed {
		b.WriteString("- Reveal deadline: " + timeLeft(h.RevealDeadline, now) +
			" — after that, anyone can settle this as a ghost hunt and split the pot among diggers.\n")
	}
	if h.TreasureCell >= 0 {
		b.WriteString("- Treasure cell: **" + strconv.Itoa(h.TreasureCell) + "**\n")
	}
	if h.Status == StatusWon {
		b.WriteString("- Winner: `" + h.Winner.String() + "` took " + formatGNOT(h.PotPaid) + "\n")
	}
	b.WriteString("- Commitment: `" + h.Commitment + "`\n\n")

	b.WriteString("## The yard\n\n")
	b.WriteString("Cells are numbered 0–24, left to right, top to bottom. ⛏️ = dug, 🏆 = treasure (after reveal).\n\n")
	for row := 0; row < 5; row++ {
		b.WriteString("|")
		for col := 0; col < 5; col++ {
			cell := row*5 + col
			mark := strconv.Itoa(cell)
			if h.TreasureCell == cell {
				mark = "🏆"
			} else if h.dugMask&(1<<uint(cell)) != 0 {
				mark = "⛏️"
			}
			b.WriteString(" " + mark + " |")
		}
		b.WriteString("\n")
		if row == 0 {
			b.WriteString("|---|---|---|---|---|\n")
		}
	}

	if len(h.Digs) > 0 {
		b.WriteString("\n## Digs\n\n| # | cell | digger |\n|---|---|---|\n")
		for i, d := range h.Digs {
			b.WriteString("| " + strconv.Itoa(i+1) + " | " + strconv.Itoa(d.Cell) + " | " + shortAddr(d.Digger) + " |\n")
		}
	}
	b.WriteString("\n[Back to the yard](" + selfPath + ") · [Rules](" + selfPath + ":rules)\n")
	return b.String()
}

func renderRules() string {
	return `# ⛏️ Gnome's Gold — rules

**The host buries gold. The diggers hunt it. The realm holds the money.**

1. **Bury.** The host picks one cell of a 5×5 grid (0–24) and a secret salt,
   publishes only ` + "`sha256(\"gnomesgold:v1:<cell>:<salt>\")`" + `, and locks a prize
   seed (at least 1 GNOT) in escrow with ` + "`CreateHunt`" + `. The commitment means the
   treasure cell can never be moved after diggers start digging.
2. **Dig.** Anyone except the host pays the fixed dig fee to claim one cell
   with ` + "`Dig`" + `. Each cell can be dug once. Every fee joins the pot.
3. **Reveal.** When digging ends (deadline, full grid, or the host closes
   early) the host calls ` + "`Reveal(cell, salt)`" + `. The realm checks it against the
   commitment. The earliest digger on the treasure cell takes the whole pot:
   seed + all dig fees, paid in the same transaction.

## Why the host cannot cheat

- **Move the gold?** Impossible — the cell is bound by the hash commitment
  published before the first dig.
- **Close early and keep the fees?** If the host closes before the deadline
  and nobody found the gold, dig fees are refunded and the host only gets
  the seed back. Early closing can never farm diggers.
- **Never reveal?** After the 48-hour reveal window, anyone can call
  ` + "`SettleGhost`" + ` and the entire pot is split among the diggers. Silence pays
  the diggers, not the host.
- **Dig their own hunt?** The host address is barred from digging. (A host
  using a second address is possible on any chain; diggers should weigh a
  host's public record — hosted, found, ghosted — on the leaderboard.)

## Payout table

| outcome | who gets what |
|---|---|
| treasure dug | finder takes seed + all dig fees |
| unfound, hunt ran its term | host reclaims seed + dig fees |
| unfound, host closed early | host reclaims seed, dig fees refunded |
| host never reveals | pot split among diggers, pro-rata per dig |
| canceled before any dig | seed refunded to host |

No admin, no rake, no randomness. Testnet only — dig for glory, not rent.

[Back to the yard](` + selfPath + `)
`
}

func renderLeaderboard() string {
	type row struct {
		addr address
		st   *PlayerStats
	}
	rows := []row{}
	for addr, st := range stats {
		rows = append(rows, row{addr, st})
	}
	// Deterministic order: winnings desc, finds desc, address asc.
	for i := 0; i < len(rows); i++ {
		for j := i + 1; j < len(rows); j++ {
			a, c := rows[i], rows[j]
			if c.st.Winnings > a.st.Winnings ||
				(c.st.Winnings == a.st.Winnings && c.st.Found > a.st.Found) ||
				(c.st.Winnings == a.st.Winnings && c.st.Found == a.st.Found && c.addr.String() < a.addr.String()) {
				rows[i], rows[j] = rows[j], rows[i]
			}
		}
	}
	var b strings.Builder
	b.WriteString("# 🏆 Leaderboard\n\n")
	if len(rows) == 0 {
		b.WriteString("No diggers yet. [Back to the yard](" + selfPath + ")\n")
		return b.String()
	}
	b.WriteString("| # | gnome | winnings | found | digs | hosted | ghosted |\n|---|---|---|---|---|---|---|\n")
	for i, r := range rows {
		if i >= 20 {
			break
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + shortAddr(r.addr) + " | " +
			formatGNOT(r.st.Winnings) + " | " + strconv.Itoa(r.st.Found) + " | " +
			strconv.Itoa(r.st.Digs) + " | " + strconv.Itoa(r.st.Hosted) + " | " +
			strconv.Itoa(r.st.Ghosted) + " |\n")
	}
	b.WriteString("\n[Back to the yard](" + selfPath + ")\n")
	return b.String()
}

// timeLeft renders a unix deadline relative to now, in coarse units.
func timeLeft(deadline, now int64) string {
	diff := deadline - now
	if diff <= 0 {
		return "passed"
	}
	if diff < 3600 {
		return "in " + strconv.FormatInt(diff/60, 10) + "m"
	}
	if diff < 86400 {
		return "in " + strconv.FormatInt(diff/3600, 10) + "h"
	}
	return "in " + strconv.FormatInt(diff/86400, 10) + "d"
}
