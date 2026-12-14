package taverntab

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// The Render pages are the product's front door: no separate
// frontend is required to use Tavern Tab. Every page ends in the
// exact gnokey commands that act on what you are looking at, with
// amounts already filled in — the distance between "I owe Bimo
// 2.5 GNOT" and having paid it should be one copy-paste.

func pkgPath() string {
	if p := unsafe.CurrentRealm().PkgPath(); p != "" {
		return p
	}
	return "gno.land/r/g15tesxqd46zlnjmx0tucxeav9qmcpjycp2ms65m/taverntab"
}

const txFlags = "-gas-fee 60000ugnot -gas-wanted 60000000 -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443"

// Render routes:
//
//	""            the tavern: stats, recent tabs, how to open one
//	"tab/3"       one tab: balances, settlement plan, full ledger
//	"how"         the rules, the maths, and the honest limitations
//	"who/g1…"     every tab an address sits at, and what they owe
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "how":
		return renderHow()
	case strings.HasPrefix(path, "tab/"):
		id, err := strconv.Atoi(path[4:])
		if err != nil || id < 1 || id > len(tabs) {
			return "# Tavern Tab\n\nNo such tab. [Back to the tavern](:)\n"
		}
		return renderTab(tabs[id-1])
	case strings.HasPrefix(path, "who/"):
		return renderWho(path[4:])
	default:
		return "# Tavern Tab\n\nUnknown page `" + mdEscape(path) + "`. [Back to the tavern](:)\n"
	}
}

func renderHome() string {
	s := realmStats()
	var b strings.Builder
	b.WriteString("# 🍺 Tavern Tab\n\n")
	b.WriteString("**Group bills, split exactly and settled in as few payments as possible — in one Gno realm, with no custody, no fees and no spreadsheet.**\n\n")
	b.WriteString("Everyone fronts something; nobody fronts everything. Tavern Tab records who paid and how each expense splits (equally, across a subset, or weighted), nets the whole history, and answers *\"so who owes whom?\"* with a plan of at most **n−1 payments** for n people — exact to the ugnot, because 100 ugnot split three ways is 34/33/33 here, never 33/33/33 and a shrug.\n\n")
	b.WriteString("| tabs opened | expenses | settlements paid | value split | value settled on-chain |\n|---:|---:|---:|---:|---:|\n")
	b.WriteString("| " + strconv.Itoa(s.tabs) + " | " + strconv.Itoa(s.expenses) + " | " +
		strconv.Itoa(s.settlements) + " | " + formatGNOT(s.volume) + " GNOT | " +
		formatGNOT(s.settled) + " GNOT |\n\n")

	if len(tabs) == 0 {
		b.WriteString("No tabs yet. The first round is on whoever opens one.\n\n")
	} else {
		b.WriteString("## Tabs at the bar\n\n| tab | people | expenses | split so far | status |\n|---|---:|---:|---:|---|\n")
		start := len(tabs) - 15
		if start < 0 {
			start = 0
		}
		for i := len(tabs) - 1; i >= start; i-- {
			t := tabs[i]
			var volume int64
			live := 0
			for _, e := range t.expenses {
				if !e.voided {
					volume += e.amount
					live++
				}
			}
			status := "open"
			switch {
			case t.closed:
				status = "✅ closed"
			case live > 0 && IsSettled(t.id):
				status = "✅ settled"
			case live > 0:
				status = "🧾 " + strconv.Itoa(len(planTransfers(t.nets()))) + " payment(s) to settle"
			}
			b.WriteString("| [#" + strconv.Itoa(t.id) + " " + mdEscape(t.name) + "](:tab/" + strconv.Itoa(t.id) + ") | " +
				strconv.Itoa(len(t.members)) + " | " + strconv.Itoa(live) + " | " +
				formatGNOT(volume) + " GNOT | " + status + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Open a tab\n\n")
	b.WriteString("You are always member #1. Addresses are checksum-verified on-chain, so a typo bounces instead of eating your friend's money.\n\n```\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + pkgPath() + "\" -func CreateTab \\\n" +
		"  -args \"Hackathon weekend\" -args \"House, food, taxis\" \\\n" +
		"  -args \"g1friend…,g1otherfriend…\" \\\n  " + txFlags + " <your-key>\n```\n\n")
	b.WriteString("[How it works, the maths, and what it deliberately does not do](:how)\n\n")
	b.WriteString("---\n*Independent hackathon project. The realm never holds funds: settlements pass through it in the same transaction. No admin key, no fee, no token, no upgrade path.*\n")
	return b.String()
}

func renderTab(t *tab) string {
	nets, fronted, shares, _ := t.ledger()
	plan := planTransfers(nets)
	var b strings.Builder
	b.WriteString("# 🍺 " + mdEscape(t.name) + "\n\n")
	if t.description != "" {
		b.WriteString(mdEscape(t.description) + "\n\n")
	}
	state := "open"
	if t.closed {
		state = "✅ closed"
	} else if len(plan) == 0 && len(t.expenses) > 0 {
		state = "✅ settled — nobody owes anybody"
	}
	b.WriteString("Tab **#" + strconv.Itoa(t.id) + "** · " + strconv.Itoa(len(t.members)) +
		" people · opened " + dateOf(t.createdAt) + " · " + state + " · [all tabs](:)\n\n")

	// Balances, with a bar your eyes can read faster than numbers.
	b.WriteString("## Who stands where\n\n| # | member | fronted | share | net (GNOT) |\n|---:|---|---:|---:|---:|\n")
	for i, m := range t.members {
		net := "✅ 0"
		if nets[i] > 0 {
			net = "🟢 **+" + formatGNOT(nets[i]) + "**"
		} else if nets[i] < 0 {
			net = "🔴 **" + formatGNOT(nets[i]) + "**"
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + t.label(i) + " `" + shortAddr(m.addr) + "` | " +
			formatGNOT(fronted[i]) + " | " + formatGNOT(shares[i]) + " | " + net + " |\n")
	}
	b.WriteString("\n")

	// The plan — the whole point of the realm.
	obligations := t.obligations()
	b.WriteString("## Settlement plan\n\n")
	switch {
	case len(t.expenses) == 0:
		b.WriteString("Nothing on the tab yet. Record the first expense below.\n\n")
	case len(plan) == 0:
		b.WriteString("✅ **Settled.** " + strconv.Itoa(obligations) +
			" individual obligations, and every balance is zero to the ugnot.\n\n")
	default:
		b.WriteString("**" + strconv.Itoa(obligations) + " individual obligations → " +
			strconv.Itoa(len(plan)) + " payment(s).** That is the entire group chat, resolved:\n\n")
		b.WriteString("| who pays | whom | amount |\n|---|---|---:|\n")
		for _, tr := range plan {
			b.WriteString("| " + t.label(tr.from) + " (#" + strconv.Itoa(tr.from+1) + ") | → " +
				t.label(tr.to) + " (#" + strconv.Itoa(tr.to+1) + ") | **" +
				formatGNOT(tr.amount) + " GNOT** |\n")
		}
		b.WriteString("\nPay your line exactly as printed — the coins go straight to your creditor in the same transaction, the ledger updates itself, and overpaying or double-paying is rejected by the realm:\n\n```\n")
		for _, tr := range plan {
			b.WriteString("# " + plainLabel(t, tr.from) + " pays " + plainLabel(t, tr.to) + "\n" +
				"gnokey maketx call -pkgpath \"" + pkgPath() + "\" -func Pay \\\n" +
				"  -args " + strconv.Itoa(t.id) + " -args \"#" + strconv.Itoa(tr.to+1) + "\"" +
				" -send " + strconv.FormatInt(tr.amount, 10) + "ugnot \\\n  " + txFlags + " <your-key>\n")
		}
		b.WriteString("```\n\n")
	}

	// Ledger.
	if len(t.expenses) > 0 {
		b.WriteString("## The ledger\n\n| # | expense | GNOT | by | split |\n|---:|---|---:|---|---|\n")
		start := 0
		if len(t.expenses) > 60 {
			start = len(t.expenses) - 60
			b.WriteString("*Showing the latest 60 of " + strconv.Itoa(len(t.expenses)) +
				" — the full ledger is `ExportCSV(" + strconv.Itoa(t.id) + ")`.*\n\n")
		}
		for _, e := range t.expenses[start:] {
			title := mdEscape(e.title)
			if e.note != "" {
				title += " — *" + mdEscape(e.note) + "*"
			}
			amount := formatGNOT(e.amount)
			if e.voided {
				title = "~~" + title + "~~ (void: " + mdEscape(e.voidReason) + ")"
				amount = "~~" + amount + "~~"
			}
			var parts []string
			for _, s := range e.shares {
				p := "#" + strconv.Itoa(s.member+1) + " " + formatGNOT(s.amount)
				if s.weight != 1 {
					p += " (×" + strconv.FormatInt(s.weight, 10) + ")"
				}
				parts = append(parts, p)
			}
			b.WriteString("| " + strconv.Itoa(e.id) + " | " + title + " | " + amount + " | " +
				t.label(e.payer) + " | " + strings.Join(parts, " · ") + " |\n")
		}
		b.WriteString("\n")
	}
	if len(t.settlements) > 0 {
		b.WriteString("## Payments made\n\n| # | from | to | amount | when |\n|---:|---|---|---:|---|\n")
		for _, s := range t.settlements {
			b.WriteString("| " + strconv.Itoa(s.id) + " | " + t.label(s.from) + " | " +
				t.label(s.to) + " | " + formatGNOT(s.amount) + " GNOT | " + dateOf(s.at) + " |\n")
		}
		b.WriteString("\n")
	}

	if !t.closed {
		b.WriteString("## Add an expense\n\n```\n" +
			"# 18.5 GNOT, you fronted it, split equally across everyone:\n" +
			"gnokey maketx call -pkgpath \"" + pkgPath() + "\" -func AddExpense \\\n" +
			"  -args " + strconv.Itoa(t.id) + " -args \"Dinner\" -args 18500000 -args \"\" -args \"\" -args \"\" \\\n  " + txFlags + " <your-key>\n\n" +
			"# Member #2 fronted the villa; #1, #2 (double share) and #3 split it:\n" +
			"gnokey maketx call -pkgpath \"" + pkgPath() + "\" -func AddExpense \\\n" +
			"  -args " + strconv.Itoa(t.id) + " -args \"Villa, 2 nights\" -args 120000000 -args \"#2\" -args \"#1,#2:2,#3\" -args \"\" \\\n  " + txFlags + " <your-key>\n```\n\n")
		b.WriteString("Amounts are ugnot (1 GNOT = 1,000,000 ugnot). Name yourself with `SetMyName`, fix mistakes with `VoidExpense` — voided rows stay visible, because a ledger you can silently rewrite is a spreadsheet.\n")
	}
	return b.String()
}

func renderWho(addr string) string {
	var b strings.Builder
	b.WriteString("# 🍺 Tabs for `" + mdEscape(addr) + "`\n\n")
	if !validAddress(addr) {
		b.WriteString("That is not a valid gno.land address (checksum failed). [Back to the tavern](:)\n")
		return b.String()
	}
	found := 0
	b.WriteString("| tab | you are | net | status |\n|---|---|---:|---|\n")
	for _, t := range tabs {
		i := t.memberIndex(address(addr))
		if i < 0 {
			continue
		}
		found++
		net := t.nets()[i]
		status := "open"
		if t.closed {
			status = "✅ closed"
		} else if net == 0 {
			status = "square"
		} else if net < 0 {
			status = "🧾 you owe"
		} else {
			status = "money coming back"
		}
		b.WriteString("| [#" + strconv.Itoa(t.id) + " " + mdEscape(t.name) + "](:tab/" + strconv.Itoa(t.id) +
			") | #" + strconv.Itoa(i+1) + " " + t.label(i) + " | " + formatGNOT(net) +
			" GNOT | " + status + " |\n")
	}
	if found == 0 {
		b.WriteString("\nNot at any table yet. [Open a tab](:)\n")
	}
	return b.String()
}

func renderHow() string {
	return `# 🍺 How Tavern Tab works

## The two hard parts, done properly

**Splitting without losing money.** 100 ugnot three ways is not 33.333… — on a
blockchain it has to be integers that sum to 100. Tavern Tab uses
*largest-remainder apportionment*, the method parliaments use for seats:
everyone gets the floor of their exact share, then the leftover ugnot go one
each to the largest fractional remainders, ties by member order. Weighted
splits work the same way. Shares are fixed when the expense is recorded and
never move again.

**Settling without eleven transfers.** Balances are always derived from the
full ledger (never cached, so they cannot drift), then netted: exact
debtor/creditor matches pay each other directly, and a greedy sweep finishes
the rest. The plan is **at most n−1 payments for n people**, every payment
positive, every balance zeroed to the ugnot.

Honesty note: the *globally* smallest number of payments is NP-hard in
general — it contains subset-sum — so any bill splitter claiming it on-chain
is bluffing. Exact-match-first greedy is optimal in the cases people actually
notice and never worse than n−1. The tests check the bound, the zeroing and
the determinism, not a marketing claim.

## Why the realm never holds your money

There is no escrow here. ` + "`Pay`" + ` forwards the coins you attach to your creditor
in the same transaction and records the payment. The amount is capped at what
can legitimately move between you two right now, so double-paying, paying the
wrong person, or paying last week's number are rejected transactions. No admin
key, no fee, no token, no upgrade path: the deployer cannot touch a tab, a
balance, or an ugnot.

Member addresses are bech32-checksum-verified **on-chain**. A friend added
with one mistyped character would be an address nobody controls; here that
transaction simply fails.

## Rules of the house

- A tab holds 2–32 members and 400 expenses; one expense is at most
  1,000,000,000 GNOT, weights 1–1000. The bounds keep all arithmetic safely
  inside int64 and every page inside query gas.
- Any member can record an expense, including for a friend who is driving.
  The ledger remembers who wrote it down. The recorder, the payer or the tab
  creator can void it — voided rows stay visible with their reason.
- Only the creator adds members or closes the tab, and a tab only closes
  when every balance is zero.
- Names are per-tab and self-chosen. Nobody renames anybody else.
- Amounts are ugnot. Fiat tabs with a settlement-day exchange rate are the
  obvious next round — the ledger maths does not change at all.

## What it deliberately does not do

No notifications, no social graph, no reputation score, no yield on your
dinner money. One realm, one job, readable in an afternoon — which, on a chain
where all source is public, is the point.

[Back to the tavern](:)
`
}

func plainLabel(t *tab, i int) string {
	if t.members[i].name != "" {
		return t.members[i].name
	}
	return "member #" + strconv.Itoa(i+1)
}

func dateOf(unix int64) string {
	if unix <= 0 {
		return "—"
	}
	return time.Unix(unix, 0).UTC().Format("2006-01-02")
}
