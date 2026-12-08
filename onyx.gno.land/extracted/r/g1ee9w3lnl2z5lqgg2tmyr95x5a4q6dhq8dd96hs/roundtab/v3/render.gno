package roundtab

import (
	"strconv"
	"strings"
)

// The realm renders itself: gnoweb serves these pages straight from chain state.
// Every page carries the exact gnokey command for the next thing a member can
// do, with the addresses already filled in.

const realmPath = "gno.land/r/g1ee9w3lnl2z5lqgg2tmyr95x5a4q6dhq8dd96hs/roundtab/v3"

// gnoweb serves a realm at /r/<pkgpath without the "gno.land/" prefix>, and a
// render path after a colon: /r/<pkgpath>:tab/1
const baseURL = "/r/g1ee9w3lnl2z5lqgg2tmyr95x5a4q6dhq8dd96hs/roundtab/v3"

func tabURL(id int) string {
	return baseURL + ":tab/" + strconv.Itoa(id)
}

func ledgerURL(id int) string {
	return tabURL(id) + "/ledger"
}

// Render is the gnoweb entry point.
func Render(path string) string {
	var b strings.Builder
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		renderHome(&b)
	case strings.HasPrefix(path, "tab/"):
		rest := strings.TrimPrefix(path, "tab/")
		if strings.HasSuffix(rest, "/ledger") {
			renderLedger(&b, strings.TrimSuffix(rest, "/ledger"))
			return b.String()
		}
		renderTab(&b, rest)
	default:
		b.WriteString("# RoundTab\n\n")
		b.WriteString("Nothing at `" + path + "`. [Back to the tabs](" + baseURL + ")\n")
	}
	return b.String()
}

func renderHome(b *strings.Builder) {
	b.WriteString("# 🍺 RoundTab\n\n")
	b.WriteString("**The tab that settles itself.** One shared bill for a table, a flat, a trip or a project — ")
	b.WriteString("written down on chain, split exactly, and settled with the fewest possible transfers.\n\n")
	b.WriteString("No wallet juggling: RoundTab never holds your money. It keeps the receipt book that everyone can read, ")
	b.WriteString("and the arithmetic that turns a pile of little bills into one line per person.\n\n")

	var total int64
	members := 0
	open := 0
	settledOpen := 0
	avarice := 0
	for _, t := range tabs {
		total += totalSpent(t)
		members += len(t.Members)
		if !t.Closed {
			open++
			if isSettled(t) {
				settledOpen++
			} else {
				avarice++
			}
		}
	}
	b.WriteString("| tabs | open | members | recorded |\n|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(len(tabs)) + " | " + strconv.Itoa(open) + " | " + strconv.Itoa(members) + " | " + formatAmount(total) + " |\n\n")

	b.WriteString("## The tabs\n\n")
	if len(tabs) == 0 {
		b.WriteString("No tabs yet. Open the first one from the command below.\n\n")
	} else {
		b.WriteString("| # | name | currency | members | spent | state |\n|---|---|---|---|---|---|\n")
		for i := len(tabs) - 1; i >= 0; i-- {
			t := tabs[i]
			state := "open"
			if t.Closed {
				state = "closed ✓"
			} else if isSettled(t) {
				state = "all square ✓"
			} else if pendingCount(t) > 0 {
				state = "waiting to confirm"
			}
			b.WriteString("| [" + strconv.Itoa(t.ID) + "](" + tabURL(t.ID) + ") | " + md(t.Name) + " | " + md(t.Currency) + " | ")
			b.WriteString(strconv.Itoa(len(t.Members)) + " | " + formatAmount(totalSpent(t)) + " " + md(t.Currency) + " | " + state + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## How a tab runs\n\n")
	b.WriteString("1. **Open it** — `CreateTab` makes you the owner and first member.\n")
	b.WriteString("2. **Write down what you paid** — `AddExpense(payer, participants, amount, note)` splits the bill evenly across the participants. Rounding leftovers go to the first participants, so shares always add up to the bill.\n")
	b.WriteString("3. **Read the plan** — the tab prints who pays whom. Compare it against the pairwise list: 6 people never need 15 transfers.\n")
	b.WriteString("4. **Settle for real** — the payer records `ProposeSettlement`; the receiver's `ConfirmSettlement` is what moves the ledger. Nobody can mark their own debt paid.\n")
	b.WriteString("5. **Close it** — when every net is zero the owner calls `CloseTab` and the tab is archived with its receipts.\n\n")
	b.WriteString("Every change appends a SHA-256 hash of the previous line, so a tab's history cannot be quietly rewritten. ")
	b.WriteString("Open a tab's ledger page to have the realm re-check the whole chain on the spot.\n\n")

	if len(keepers) > 0 {
		b.WriteString("## Tab keepers\n\n")
		b.WriteString("| address | opened | joined | confirmed receipts | paid out |\n|---|---|---|---|---|\n")
		best := topKeepers(5)
		for _, k := range best {
			b.WriteString("| " + shortAddr(k.Addr) + " | " + strconv.Itoa(k.TabsCreated) + " | " + strconv.Itoa(k.TabsJoined) + " | " + strconv.Itoa(k.Confirmed) + " | " + formatAmount(k.VolumeSettled) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Start a tab\n\n")
	b.WriteString("```sh\ngnokey maketx call -pkgpath " + realmPath + " -func CreateTab \\\n")
	b.WriteString("  -args \"Friday round\" -args \"KRW\" -args \"Alice\" \\\n")
	b.WriteString("  -gas-fee 1000000ugnot -gas-wanted 5000000 -chainid onyx-1 \\\n")
	b.WriteString("  -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n```\n\n")
	b.WriteString("Then share the tab link; everyone else joins with `JoinTab(tabID, name)`.\n")
}

func renderTab(b *strings.Builder, idStr string) {
	id, err := strconv.Atoi(idStr)
	if err != nil {
		b.WriteString("# RoundTab\n\n`" + md(idStr) + "` is not a tab id. [Back to the tabs](" + baseURL + ")\n")
		return
	}
	t := tabByID(id)
	if t == nil {
		b.WriteString("# RoundTab\n\nThere is no tab #" + strconv.Itoa(id) + ". [Back to the tabs](" + baseURL + ")\n")
		return
	}

	state := "🟢 open"
	if t.Closed {
		state = "📕 closed"
	} else if isSettled(t) {
		state = "✅ all square"
	} else if pendingCount(t) > 0 {
		state = "⏳ waiting for a receipt"
	}

	b.WriteString("# " + md(t.Name) + "\n\n")
	b.WriteString("Tab **#" + strconv.Itoa(t.ID) + "** · " + md(t.Currency) + " · opened by " + displayName(t, t.Owner))
	b.WriteString(" on " + t.CreatedAt.UTC().Format("02 Jan 2006 15:04") + " UTC · " + state + "\n\n")
	b.WriteString("[all tabs](" + baseURL + ") · [full receipt audit](" + ledgerURL(t.ID) + ")\n\n")

	// Summary numbers.
	var outstanding int64
	for _, m := range t.Members {
		if m.Net > 0 {
			outstanding += m.Net
		}
	}
	b.WriteString("| spent | settled so far | still to settle | lines |\n|---|---|---|---|\n")
	b.WriteString("| " + formatAmount(totalSpent(t)) + " " + md(t.Currency) + " | " + formatAmount(settledAmount(t)) + " " + md(t.Currency) + " | ")
	b.WriteString(formatAmount(outstanding) + " " + md(t.Currency) + " | " + count(len(t.Expenses), "expense", "expenses") + ", " + count(len(t.Settlements), "settlement", "settlements") + " |\n\n")

	// Balances.
	b.WriteString("## The table\n\n")
	b.WriteString("| member | paid | net |\n|---|---|---|\n")
	for _, m := range t.Members {
		net := "—"
		if m.Net > 0 {
			net = "gets back **" + formatAmount(m.Net) + "**"
		} else if m.Net < 0 {
			net = "owes **" + formatAmount(-m.Net) + "**"
		}
		b.WriteString("| " + md(m.Name) + " | " + formatAmount(m.Paid) + " | " + net + " |\n")
	}
	b.WriteString("\n")

	// Plan.
	b.WriteString("## Settle up\n\n")
	plan := SettlePlan(t)
	if len(plan) == 0 {
		b.WriteString("Everyone is square. 🎉\n\n")
	} else {
		for i, tr := range plan {
			b.WriteString(strconv.Itoa(i+1) + ". **" + displayName(t, tr.From) + "** pays **" + displayName(t, tr.To) + "** ")
			b.WriteString(formatAmount(tr.Amount) + " " + md(t.Currency) + "\n")
		}
		b.WriteString("\n" + count(len(plan), "transfer", "transfers"))
		if pairs := openPairs(t); len(plan) < pairs {
			b.WriteString(" instead of " + strconv.Itoa(pairs) + " if each debtor paid each creditor")
		}
		b.WriteString(".\n\n")
	}

	// Pending settlements.
	pending := 0
	for _, s := range t.Settlements {
		if s.Status == StatusPending {
			pending++
		}
	}
	if pending > 0 {
		b.WriteString("## Waiting for a receipt\n\n")
		b.WriteString("| # | payer says they paid | receiver | amount |\n|---|---|---|---|\n")
		for _, s := range t.Settlements {
			if s.Status != StatusPending {
				continue
			}
			b.WriteString("| " + strconv.Itoa(s.ID) + " | " + displayName(t, s.From) + " | " + displayName(t, s.To) + " | " + formatAmount(s.Amount) + " |\n")
		}
		b.WriteString("\nThe receiver confirms with `ConfirmSettlement(id)`; until then the tab does not move.\n\n")
	}

	// Recent receipts.
	b.WriteString("## Receipts\n\n")
	ok, checked, failed := VerifyLedger(t)
	b.WriteString("Chain: ")
	if ok {
		b.WriteString("✅ **" + strconv.Itoa(checked) + " lines verified** · head `" + shortHash(HeadHash(t)) + "…`\n\n")
	} else {
		b.WriteString("❌ **line " + strconv.Itoa(failed) + " does not match its hash**\n\n")
	}
	if len(t.Entries) == 0 {
		b.WriteString("No receipts yet.\n\n")
	} else {
		start := 0
		if len(t.Entries) > 8 {
			start = len(t.Entries) - 8
		}
		b.WriteString("| # | when (UTC) | what | who | amount | note | hash |\n|---|---|---|---|---|---|---|\n")
		for _, e := range t.Entries[start:] {
			what := e.Kind
			if e.Kind == KindSettlement {
				what = "paid"
			}
			b.WriteString("| " + strconv.Itoa(e.Seq) + " | " + e.At.UTC().Format("02 Jan 15:04") + " | " + what + " | " + displayName(t, e.Actor) + " | " + formatAmount(e.Amount) + " | ")
			b.WriteString(md(e.Note) + " | `" + shortHash(e.Hash) + "` |\n")
		}
		b.WriteString("\n[every line, every hash](" + ledgerURL(t.ID) + ")\n\n")
	}

	// Expense list.
	if len(t.Expenses) > 0 {
		b.WriteString("## Bills\n\n")
		b.WriteString("| # | paid by | amount | split between | note |\n|---|---|---|---|---|\n")
		for _, e := range t.Expenses {
			names := make([]string, len(e.Participants))
			for i, p := range e.Participants {
				names[i] = displayName(t, p)
			}
			b.WriteString("| " + strconv.Itoa(e.ID) + " | " + displayName(t, e.Payer) + " | " + formatAmount(e.Amount) + " | ")
			b.WriteString(md(strings.Join(names, ", ")) + " | " + md(e.Note) + " |\n")
		}
		b.WriteString("\n")
	}

	// Commands for this tab.
	b.WriteString("## Commands for this tab\n\n")
	b.WriteString("```sh\n")
	b.WriteString("# join (if you are not on the table yet)\n")
	b.WriteString("gnokey maketx call -pkgpath " + realmPath + " -func JoinTab -args " + strconv.Itoa(t.ID) + " -args \"Alice\" \\\n  -gas-fee 1000000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n\n")
	b.WriteString("# write down a bill you paid (participants: \"all\" or comma separated addresses)\n")
	b.WriteString("gnokey maketx call -pkgpath " + realmPath + " -func AddExpense -args " + strconv.Itoa(t.ID) + " \\\n  -args \"<payer address>\" -args \"all\" -args 48000 -args \"dinner\" \\\n  -gas-fee 1000000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n\n")
	b.WriteString("# record a payment you sent (the receiver confirms it)\n")
	b.WriteString("gnokey maketx call -pkgpath " + realmPath + " -func ProposeSettlement -args " + strconv.Itoa(t.ID) + " \\\n  -args \"<receiver address>\" -args 16000 -args \"bank transfer\" \\\n  -gas-fee 1000000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n")
	b.WriteString("```\n\n")
	b.WriteString("Members here: ")
	for i, m := range t.Members {
		if i > 0 {
			b.WriteString(" · ")
		}
		b.WriteString(md(m.Name) + " `" + m.Addr.String() + "`")
	}
	b.WriteString("\n")
}

func renderLedger(b *strings.Builder, idStr string) {
	id, err := strconv.Atoi(idStr)
	if err != nil {
		b.WriteString("# RoundTab\n\n`" + md(idStr) + "` is not a tab id.\n")
		return
	}
	t := tabByID(id)
	if t == nil {
		b.WriteString("# RoundTab\n\nThere is no tab #" + strconv.Itoa(id) + ". [Back](" + baseURL + ")\n")
		return
	}
	ok, checked, failed := VerifyLedger(t)

	b.WriteString("# Receipt audit — " + md(t.Name) + "\n\n")
	b.WriteString("[back to the tab](" + tabURL(t.ID) + ")\n\n")
	if ok {
		b.WriteString("✅ **Intact.** All " + strconv.Itoa(checked) + " lines hash-chain from `genesis` to `" + shortHash(HeadHash(t)) + "…`, re-computed on chain just now.\n\n")
	} else {
		b.WriteString("❌ **Broken at line " + strconv.Itoa(failed) + ".** [back to the tab](" + tabURL(t.ID) + ")\n\n")
	}
	b.WriteString("Each line's SHA-256 covers every field of the line plus the hash of the line before it. ")
	b.WriteString("A single edited number changes every hash after it, which the realm would show here.\n\n")

	if len(t.Entries) == 0 {
		b.WriteString("No receipts yet.\n")
		return
	}
	b.WriteString("| # | when (UTC) | kind | actor | amount | detail | prev | hash |\n|---|---|---|---|---|---|---|---|\n")
	for _, e := range t.Entries {
		b.WriteString("| " + strconv.Itoa(e.Seq) + " | " + e.At.UTC().Format("02 Jan 2006 15:04:05") + " | " + e.Kind + " | " + displayName(t, e.Actor) + " | ")
		b.WriteString(formatAmount(e.Amount) + " | `" + shortHash(e.Detail) + "` | `" + shortHash(e.PrevHash) + "` | `" + shortHash(e.Hash) + "` |\n")
	}
	b.WriteString("\n" + strconv.Itoa(len(t.Entries)) + " lines · head `" + HeadHash(t) + "`\n")
}

// --- render helpers ---

func displayName(t *Tab, a address) string {
	if m := memberOf(t, a); m != nil {
		return md(m.Name)
	}
	return shortAddr(a)
}

// md makes free text safe inside a markdown table cell.
func md(s string) string {
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "<", "(")
	s = strings.ReplaceAll(s, ">", ")")
	return s
}

// count renders "1 expense" / "3 expenses".
func count(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}

// openPairs is how many transfers a naive "each debtor pays each creditor"
// list needs for the members that still have a balance.
func openPairs(t *Tab) int {
	debtors, creditors := 0, 0
	for _, m := range t.Members {
		if m.Net < 0 {
			debtors++
		} else if m.Net > 0 {
			creditors++
		}
	}
	return debtors * creditors
}

// topKeepers returns the keepers with the most confirmed receipts.
func topKeepers(max int) []*KeeperStats {
	out := make([]*KeeperStats, 0, len(keepers))
	for _, k := range keepers {
		out = append(out, k)
	}
	for i := 1; i < len(out); i++ {
		for j := i; j > 0; j-- {
			a, b := out[j-1], out[j]
			if b.Confirmed > a.Confirmed || (b.Confirmed == a.Confirmed && b.VolumeSettled > a.VolumeSettled) {
				out[j-1], out[j] = b, a
				continue
			}
			break
		}
	}
	if len(out) > max {
		out = out[:max]
	}
	return out
}
