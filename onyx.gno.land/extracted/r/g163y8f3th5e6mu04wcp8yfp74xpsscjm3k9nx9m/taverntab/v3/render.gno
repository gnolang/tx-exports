package taverntab

import (
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/g163y8f3th5e6mu04wcp8yfp74xpsscjm3k9nx9m/tabkit"
	"gno.land/p/nt/ufmt/v0"
)

const remote = "https://rpc.onyx.testnets.gno.land:443"
const chainID = "onyx-1"

// Render is what gnoweb shows. An empty path is the tavern floor, "tab/<id>"
// is one tab, "help" is the how-to, and anything else is a 404.
func Render(path string) string {
	path = strings.TrimSpace(path)
	if path == "" || path == "/" {
		return renderIndex()
	}
	if path == "help" {
		return renderHelp()
	}
	if id, ok := parseTabPath(path); ok {
		if !tabs.Has(idKey(id)) {
			return renderNotFound(id)
		}
		return renderTab(tabs.Get(idKey(id)).(*Tab))
	}
	return renderNotFound(0)
}

// --- index ------------------------------------------------------------------

func renderIndex() string {
	var b strings.Builder

	b.WriteString("# 🍺 Tavern Tab\n\n")
	b.WriteString("**One tab for the whole crew.** Log what you paid, and the realm works out who owes whom — then a single `gnokey` command moves the GNOT.\n\n")

	var open, closed, rounds int
	var volume int64
	tabs.Iterate("", "", func(_ string, v any) bool {
		t := v.(*Tab)
		if t.Closed {
			closed++
		} else {
			open++
		}
		rounds += len(t.Rounds)
		volume += t.total()
		return false
	})
	b.WriteString(ufmt.Sprintf("`%d open` · `%d closed` · `%d rounds` · `%s GNOT` poured\n\n",
		open, closed, rounds, tabkit.FormatGNOT(volume)))
	b.WriteString("[How it works](/r/" + LinkBase + ":help) · [Open a tab](/r/" + LinkBase + "$help&func=OpenTab)\n\n")
	b.WriteString("---\n\n")

	if tabs.Size() == 0 {
		b.WriteString("## The tavern is quiet\n\n")
		b.WriteString("No tabs yet. Be the first to pull up a stool:\n\n")
		b.WriteString("```sh\ngnokey maketx call -pkgpath \"" + RealmPath + "\" -func \"OpenTab\" -args \"Friday night\" \\\n")
		b.WriteString("  -gas-fee 40000ugnot -gas-wanted 30000000 -chainid " + chainID + " -remote " + remote + " tavern\n```\n")
		return b.String()
	}

	openRows := ""
	closedRows := ""
	tabs.ReverseIterate("", "", func(_ string, v any) bool {
		t := v.(*Tab)
		row := tabRow(t)
		if t.Closed {
			closedRows += row
		} else {
			openRows += row
		}
		return false
	})

	if openRows != "" {
		b.WriteString("## Open tabs\n\n")
		b.WriteString("| Tab | Host | Crew | Rounds | Bill | State |\n")
		b.WriteString("|---|---|---|---|---|---|\n")
		b.WriteString(openRows)
		b.WriteString("\n")
	}
	if closedRows != "" {
		b.WriteString("## Closed tabs\n\n")
		b.WriteString("| Tab | Host | Crew | Rounds | Bill | State |\n")
		b.WriteString("|---|---|---|---|---|---|\n")
		b.WriteString(closedRows)
		b.WriteString("\n")
	}

	b.WriteString("---\n\n## Pull up a stool\n\n")
	b.WriteString("1. **Open a tab** and invite the crew by sharing its link.\n")
	b.WriteString("2. **Join** — everyone who is paying adds themselves to the table.\n")
	b.WriteString("3. **Add a round** each time someone pays. The realm splits it evenly, to the ugnot.\n")
	b.WriteString("4. **Settle** — the realm names who pays whom; pay it from your own wallet in one command.\n\n")
	b.WriteString("Full commands: [how it works](/r/" + LinkBase + ":help)\n")
	return b.String()
}

func tabRow(t *Tab) string {
	state := "open"
	if t.Closed {
		state = "✅ closed"
	} else {
		left := len(t.transfers())
		if left == 0 {
			state = "all square"
		} else {
			state = ufmt.Sprintf("%d to settle", left)
		}
	}
	return ufmt.Sprintf("| [#%d](/r/%s:tab/%d) **%s** | %s | %d | %d | %s GNOT | %s |\n",
		t.ID, LinkBase, t.ID, cell(t.Title), t.memberName(t.Host), len(t.Members),
		len(t.Rounds), tabkit.FormatGNOT(t.total()), state)
}

// --- one tab ----------------------------------------------------------------

func renderTab(t *Tab) string {
	var b strings.Builder

	status := "**open**"
	if t.Closed {
		status = "**✅ closed**"
	}
	b.WriteString(ufmt.Sprintf("# 🍺 %s\n\n", t.Title))
	b.WriteString(ufmt.Sprintf("Host **%s** · opened %s · %s\n\n", t.memberName(t.Host), stamp(t.Opened), status))
	b.WriteString(ufmt.Sprintf("`%d rounds` · `%s GNOT` · `%d at the table`\n\n",
		len(t.Rounds), tabkit.FormatGNOT(t.total()), len(t.Members)))
	b.WriteString("[← all tabs](/r/" + LinkBase + ") · [help](/r/" + LinkBase + ":help)\n\n")
	if !t.Closed {
		b.WriteString("[Join this tab](/r/" + LinkBase + "$help&func=JoinTab&id=" + strconv.FormatUint(t.ID, 10) + "&name=)")
		b.WriteString(" · [Add a round](/r/" + LinkBase + "$help&func=AddRound&id=" + strconv.FormatUint(t.ID, 10) + "&amount=&note=)")
		if len(t.transfers()) > 0 {
			first := t.transfers()[0]
			b.WriteString(" · [Pay " + tabkit.FormatGNOT(first.Amount) + " GNOT](/r/" + LinkBase + "$help&func=Settle&id=" + strconv.FormatUint(t.ID, 10) + "&to=" + first.To.String() + ")")
		}
		b.WriteString("\n\n")
	}
	b.WriteString("---\n\n")

	if len(t.Members) == 1 {
		b.WriteString("## You are the first one here\n\n")
		b.WriteString("Share this page with the crew and have them join, so the next round splits fairly:\n\n")
		b.WriteString("```sh\ngnokey maketx call -pkgpath \"" + RealmPath + "\" -func \"JoinTab\" -args " + strconv.FormatUint(t.ID, 10) + " -args \"your name\" \\\n")
		b.WriteString("  -gas-fee 40000ugnot -gas-wanted 30000000 -chainid " + chainID + " -remote " + remote + " tavern\n```\n\n")
	}

	b.WriteString("## The bill\n\n")
	b.WriteString("| Member | Paid | Share | Settled (net) | Position |\n")
	b.WriteString("|---|---|---|---|---|\n")
	for _, m := range t.Members {
		pos := t.positionOf(m.Addr)
		b.WriteString(ufmt.Sprintf("| %s | %s | %s | %s | %s |\n",
			cell(t.memberName(m.Addr)),
			tabkit.FormatGNOT(t.paidBy(m.Addr)),
			tabkit.FormatGNOT(t.shareOf(m.Addr)),
			tabkit.FormatGNOT(t.settled(m.Addr)),
			positionCell(pos)))
	}
	b.WriteString("\n")

	trs := t.transfers()
	if len(trs) == 0 {
		if len(t.Rounds) == 0 {
			b.WriteString("No rounds yet — the first beer is still on the table.\n\n")
		} else {
			b.WriteString("**All square.** 🍻 Nothing left to settle")
			if !t.Closed && len(t.Rounds) > 0 {
				b.WriteString(" — the host can [close the tab](/r/" + LinkBase + "$help&func=CloseTab&id=" + strconv.FormatUint(t.ID, 10) + ")")
			}
			b.WriteString(".\n\n")
		}
	} else {
		b.WriteString("## Who pays whom\n\n")
		b.WriteString("| From | To | Amount | Pay |\n")
		b.WriteString("|---|---|---|---|\n")
		for _, tr := range trs {
			b.WriteString(ufmt.Sprintf("| %s | %s | **%s GNOT** | [Settle](/r/%s$help&func=Settle&id=%d&to=%s) |\n",
				cell(t.memberName(tr.From)), cell(t.memberName(tr.To)),
				tabkit.FormatGNOT(tr.Amount), LinkBase, t.ID, tr.To.String()))
		}
		b.WriteString("\n")
	}

	if len(t.Members) > 0 {
		b.WriteString("### Where everyone stands\n\n")
		b.WriteString("```\n")
		for _, m := range t.Members {
			b.WriteString(bar(t.memberName(m.Addr), t.positionOf(m.Addr)))
		}
		b.WriteString("```\n\n")
	}

	if len(t.Rounds) > 0 {
		b.WriteString("## Rounds\n\n")
		b.WriteString("| # | Paid by | Amount | Note | When |\n")
		b.WriteString("|---|---|---|---|---|\n")
		start := 0
		if len(t.Rounds) > 20 {
			start = len(t.Rounds) - 20
		}
		for i := len(t.Rounds) - 1; i >= start; i-- {
			r := t.Rounds[i]
			note := r.Note
			if note == "" {
				note = "—"
			}
			b.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %s |\n",
				r.No, cell(t.memberName(r.Payer)), tabkit.FormatGNOT(r.Amount), cell(note), stamp(r.At)))
		}
		if start > 0 {
			b.WriteString(ufmt.Sprintf("| … | | | %d earlier rounds | |\n", start))
		}
		b.WriteString("\n")
	}

	if len(t.Payments) > 0 {
		b.WriteString("## Settlements\n\n")
		b.WriteString("| From | To | Amount | When |\n")
		b.WriteString("|---|---|---|---|\n")
		start := 0
		if len(t.Payments) > 10 {
			start = len(t.Payments) - 10
		}
		for i := len(t.Payments) - 1; i >= start; i-- {
			p := t.Payments[i]
			b.WriteString(ufmt.Sprintf("| %s | %s | %s | %s |\n",
				cell(t.memberName(p.From)), cell(t.memberName(p.To)), tabkit.FormatGNOT(p.Amount), stamp(p.At)))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Add a round\n\n")
	b.WriteString(ufmt.Sprintf("```sh\ngnokey maketx call -pkgpath \"%s\" -func \"AddRound\" -args %d -args 25000000 -args \"two rounds of ale\" \\\n",
		RealmPath, t.ID))
	b.WriteString("  -gas-fee 40000ugnot -gas-wanted 30000000 -chainid " + chainID + " -remote " + remote + " tavern\n```\n\n")

	if len(trs) > 0 {
		tr := trs[0]
		b.WriteString("## Settle from your terminal\n\n")
		b.WriteString("Each line of *Who pays whom* is one `gnokey` call. The realm forwards the GNOT straight to whoever is owed, so the coins leave the payer's wallet and land in the other one in a single transaction. Here is the first one:\n\n")
		b.WriteString(ufmt.Sprintf("```sh\ngnokey maketx call -pkgpath \"%s\" -func \"Settle\" -args %d -args %s \\\n",
			RealmPath, t.ID, tr.To.String()))
		b.WriteString(ufmt.Sprintf("  -send %dugnot -gas-fee 40000ugnot -gas-wanted 30000000 -chainid %s -remote %s tavern\n```\n\n",
			tr.Amount, chainID, remote))
	}
	return b.String()
}

// --- help -------------------------------------------------------------------

func renderHelp() string {
	return "# 🍺 How Tavern Tab works\n\n" +
		"Tavern Tab splits a shared bill on-chain and settles it with real GNOT.\n\n" +
		"## 1. Open a tab\n\n" +
		"```sh\ngnokey maketx call -pkgpath \"" + RealmPath + "\" -func \"OpenTab\" -args \"Friday night\" \\\n" +
		"  -gas-fee 40000ugnot -gas-wanted 30000000 -chainid " + chainID + " -remote " + remote + " tavern\n```\n\n" +
		"The caller becomes the host and the first member. The call returns the tab id.\n\n" +
		"## 2. Join the table\n\n" +
		"```sh\ngnokey maketx call -pkgpath \"" + RealmPath + "\" -func \"JoinTab\" -args 1 -args \"Mina\" \\\n" +
		"  -gas-fee 40000ugnot -gas-wanted 30000000 -chainid " + chainID + " -remote " + remote + " alice\n```\n\n" +
		"Anyone can join an open tab, up to 12 people. A name is what the crew sees instead of your address.\n\n" +
		"## 3. Add a round\n\n" +
		"```sh\ngnokey maketx call -pkgpath \"" + RealmPath + "\" -func \"AddRound\" -args 1 -args 25000000 -args \"two rounds of ale\" \\\n" +
		"  -gas-fee 40000ugnot -gas-wanted 30000000 -chainid " + chainID + " -remote " + remote + " tavern\n```\n\n" +
		"25 GNOT (25,000,000 ugnot) is split across everyone seated at that moment. Shares are frozen with the round, so people who join later do not inherit earlier bills. An amount that does not divide evenly puts the spare ugnot on the first members in join order — the shares always sum back to the exact amount.\n\n" +
		"## 4. Settle up\n\n" +
		"The tab page lists who pays whom. Pay it with the GNOT attached to the call:\n\n" +
		"```sh\ngnokey maketx call -pkgpath \"" + RealmPath + "\" -func \"Settle\" -args 1 -args g1... -send 8000000ugnot \\\n" +
		"  -gas-fee 40000ugnot -gas-wanted 30000000 -chainid " + chainID + " -remote " + remote + " alice\n```\n\n" +
		"The realm checks that the attached amount does not exceed the debt, then forwards it to the member you owe with the banker. Partial payments are fine; the tab recalculates after each one.\n\n" +
		"## 5. Close the tab\n\n" +
		"When every balance is zero the host closes it, and it moves to the closed list as a small piece of crew history.\n\n" +
		"## Why it is built this way\n\n" +
		"- **Shares are frozen per round.** Re-splitting history when someone joins or leaves would silently change what people owe.\n" +
		"- **Settlement is push-only.** Gno has no `transferFrom`; the payer attaches coins and the realm forwards them, guarded by `IsUserCall` plus an `OriginSend` check so a wrapper realm cannot fake a payment.\n" +
		"- **The math is a separate package.** `tabkit` is pure functions with tests; the realm only stores state and moves coins.\n"
}

// --- helpers ----------------------------------------------------------------

func renderNotFound(id uint64) string {
	if id == 0 {
		return "# 404\n\nThat page is not on the menu. [Back to the tavern](/r/" + LinkBase + ")\n"
	}
	return ufmt.Sprintf("# 404\n\nTab #%d does not exist. [Back to the tavern](/r/%s)\n", id, LinkBase)
}

func parseTabPath(path string) (uint64, bool) {
	if !strings.HasPrefix(path, "tab/") {
		return 0, false
	}
	id, err := strconv.ParseUint(strings.TrimPrefix(path, "tab/"), 10, 64)
	if err != nil || id == 0 {
		return 0, false
	}
	return id, true
}

func (t *Tab) positionOf(addr address) int64 {
	var v int64
	for _, n := range t.positions() {
		if n.Addr == addr {
			v = n.Amount
		}
	}
	return v
}

func positionCell(v int64) string {
	if v == 0 {
		return "✅ square"
	}
	if v > 0 {
		return "**+" + tabkit.FormatGNOT(v) + "**"
	}
	return "**−" + tabkit.FormatGNOT(-v) + "**"
}

// bar draws one line of the standings chart: 20 columns for the largest
// position in the tab, so a glance shows who is carrying whom.
func bar(name string, v int64) string {
	width := 20
	label := pad(name, 14)
	// Scale by the tab's largest absolute position would be nicer, but a fixed
	// 1 GNOT per column keeps lines comparable between tabs.
	const unit = int64(1_000_000)
	n := int(v / unit)
	if n < 0 {
		n = -n
	}
	if n > width {
		n = width
	}
	if n == 0 && v != 0 {
		n = 1
	}
	line := label + " "
	if v < 0 {
		line += strings.Repeat("·", width-n) + strings.Repeat("█", n)
	} else {
		line += strings.Repeat("█", n) + strings.Repeat("·", width-n)
	}
	if v == 0 {
		line += "  square"
	} else if v > 0 {
		line += "  +" + tabkit.FormatGNOT(v)
	} else {
		line += "  −" + tabkit.FormatGNOT(-v)
	}
	return line + "\n"
}

// pad returns s fitted to exactly n runes: padded with spaces when short,
// cut with an ellipsis when long. Counting runes keeps Korean names aligned.
func pad(s string, n int) string {
	count := utf8.RuneCountInString(s)
	if count > n {
		r := []rune(s)
		return string(r[:n-1]) + "…"
	}
	for i := count; i < n; i++ {
		s += " "
	}
	return s
}

func stamp(t time.Time) string {
	return t.UTC().Format("02 Jan 2006 15:04") + " UTC"
}

// cell makes text safe for a markdown table cell.
func cell(s string) string {
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "[", "(")
	s = strings.ReplaceAll(s, "]", ")")
	return strings.TrimSpace(s)
}
