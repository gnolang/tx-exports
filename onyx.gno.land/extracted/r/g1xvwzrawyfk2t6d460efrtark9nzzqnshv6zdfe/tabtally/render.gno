package tabtally

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	tt "gno.land/p/g1xvwzrawyfk2t6d460efrtark9nzzqnshv6zdfe/tabtally"
)

// Render serves gnoweb:
//
//	""               home page: how it works and the latest tabs
//	"tab/<id>"       one tab: balances, what to pay, expenses, payments
//	"member/<g1...>" every tab an address belongs to
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "tab/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "tab/"))
		if err != nil {
			return "# Not found\n\nTab ids are numbers, like `tab/1`.\n"
		}
		v := tabs.Get(key(id))
		if v == nil {
			return "# Not found\n\nThere is no tab " + strconv.Itoa(id) + ".\n"
		}
		return renderTab(v.(*Tab))
	case strings.HasPrefix(path, "member/"):
		return renderMember(address(strings.TrimPrefix(path, "member/")))
	}
	return "# Not found\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🍻 TabTally\n\n")
	b.WriteString("**Split the bill on-chain, settle up in GNOT.** Open a tab with your friends, log who paid for what, ")
	b.WriteString("and pay what you owe with one transaction. The ledger is exact (no rounding dust), balances always sum to zero, ")
	b.WriteString("and the suggested settlement never needs more than *n−1* payments for *n* people.\n\n")
	b.WriteString("## How it works\n\n")
	b.WriteString("1. " + fnLink("Create a tab", "CreateTab", "name", "", "members", "") + " and list your friends' addresses.\n")
	b.WriteString("2. Whoever pays a bill logs it with `AddExpense` (equal split, or weights like `1,2,1`).\n")
	b.WriteString("3. Open the tab page: it shows who owes whom and the shortest way to settle.\n")
	b.WriteString("4. Debtors call `Settle` with GNOT attached; the coins go straight to the person they owe.\n\n")

	b.WriteString("## Latest tabs\n\n")
	if lastID == 0 {
		b.WriteString("_No tabs yet — be the first._\n")
	} else {
		shown := 0
		for id := lastID; id >= 1 && shown < 10; id-- {
			v := tabs.Get(key(id))
			if v == nil {
				continue
			}
			t := v.(*Tab)
			status := "open"
			if len(t.Expenses) > 0 && t.Ledger.IsSettled() {
				status = "✅ settled"
			}
			b.WriteString("- [" + t.Name + "](" + base() + ":tab/" + strconv.Itoa(t.ID) + ") — " +
				strconv.Itoa(len(t.Ledger.Members())) + " people, " + strconv.Itoa(len(t.Expenses)) + " expenses, " + status + "\n")
			shown++
		}
	}
	b.WriteString("\n---\n")
	b.WriteString("Tabs: " + strconv.Itoa(lastID) + " · Settled through the realm: " + gnot(totalSettled) + "\n")
	return b.String()
}

func renderTab(t *Tab) string {
	var b strings.Builder
	id := strconv.Itoa(t.ID)
	b.WriteString("# 🍻 " + t.Name + "\n\n")
	b.WriteString("Tab #" + id + " · opened " + t.Created.Format("2006-01-02") + " by `" + short(t.Owner) + "`\n\n")

	members := t.Ledger.Members()
	b.WriteString("## Balances\n\n| Member | Balance | |\n|---|---:|---|\n")
	for _, m := range members {
		n := t.Ledger.Net(m)
		note := "settled"
		if n > 0 {
			note = "is owed"
		} else if n < 0 {
			note = "owes"
		}
		b.WriteString("| `" + string(m) + "` | " + signed(n) + " | " + note + " |\n")
	}

	b.WriteString("\n## Settle up\n\n")
	plan := t.Ledger.Plan()
	if len(plan) == 0 {
		if len(t.Expenses) == 0 {
			b.WriteString("_No expenses yet._\n")
		} else {
			b.WriteString("✅ **All settled.** Nobody owes anything.\n")
		}
	} else {
		b.WriteString("Shortest way to square everyone (" + strconv.Itoa(len(plan)) + " payment" + plural(len(plan)) + "):\n\n")
		for _, p := range plan {
			b.WriteString("- `" + short(p.From) + "` pays **" + gnot(p.Amount) + "** to `" + short(p.To) + "` — " +
				settleLink(t.ID, p) + "\n")
		}
		b.WriteString("\n_To settle from a command line, attach the amount: `-send " + "<amount>ugnot` on `Settle`._\n")
	}

	b.WriteString("\n## Expenses\n\n")
	if len(t.Expenses) == 0 {
		b.WriteString("_Nothing logged yet._ " + fnLink("Add one", "AddExpense", "tabID", id, "desc", "", "amount", "", "participants", "", "weights", "") + "\n")
	} else {
		b.WriteString("| # | What | Paid by | Amount | Split between |\n|---:|---|---|---:|---|\n")
		for i := len(t.Expenses) - 1; i >= 0; i-- {
			e := t.Expenses[i]
			desc := e.Desc
			amt := gnot(e.Amount)
			if e.Voided {
				desc = "~~" + desc + "~~ (voided)"
				amt = "~~" + amt + "~~"
			}
			b.WriteString("| " + strconv.Itoa(e.ID) + " | " + desc + " | `" + short(e.Payer) + "` | " + amt + " | " + sharesText(e.Shares) + " |\n")
		}
		b.WriteString("\n" + fnLink("Add expense", "AddExpense", "tabID", id, "desc", "", "amount", "", "participants", "", "weights", "") + "\n")
	}

	if len(t.Payments) > 0 {
		b.WriteString("\n## Payments made\n\n")
		for _, p := range t.Payments {
			b.WriteString("- " + p.At.Format("2006-01-02 15:04") + " — `" + short(p.From) + "` → `" + short(p.To) + "`: " + gnot(p.Amount) + "\n")
		}
	}
	b.WriteString("\n---\n[← all tabs](" + base() + ")\n")
	return b.String()
}

func renderMember(a address) string {
	if !a.IsValid() {
		return "# Not found\n\nThat is not a valid address.\n"
	}
	var b strings.Builder
	b.WriteString("# Tabs for `" + short(a) + "`\n\n")
	ids := memberTabs(a)
	if len(ids) == 0 {
		b.WriteString("_Not in any tab._\n")
		return b.String()
	}
	var net int64
	for _, id := range ids {
		t := mustTab(id)
		n := t.Ledger.Net(a)
		net += n
		b.WriteString("- [" + t.Name + "](" + base() + ":tab/" + strconv.Itoa(id) + ") — " + signed(n) + "\n")
	}
	b.WriteString("\nOverall: " + signed(net) + "\n")
	return b.String()
}

// ---- formatting helpers ----

func base() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

// fnLink builds a gnoweb help link that opens the call form for fn.
func fnLink(title, fn string, kv ...string) string {
	u := base() + "$help&func=" + fn
	for i := 0; i+1 < len(kv); i += 2 {
		u += "&" + kv[i] + "=" + kv[i+1]
	}
	return "[" + title + "](" + u + ")"
}

func settleLink(tabID int, p tt.Transfer) string {
	u := base() + "$help&func=Settle&tabID=" + strconv.Itoa(tabID) + "&to=" + string(p.To) +
		"&.send=" + strconv.FormatInt(p.Amount, 10) + "ugnot"
	return "[Settle](" + u + ")"
}

func sharesText(shares []tt.Share) string {
	parts := make([]string, len(shares))
	for i, s := range shares {
		parts[i] = "`" + short(s.Member) + "` " + gnot(s.Amount)
	}
	return strings.Join(parts, ", ")
}

func short(a address) string {
	s := string(a)
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func plural(n int) string {
	if n == 1 {
		return ""
	}
	return "s"
}

// gnot formats ugnot as GNOT with up to 6 decimals, e.g. 1500000 -> "1.5 GNOT".
func gnot(u int64) string {
	neg := u < 0
	if neg {
		u = -u
	}
	whole := u / 1000000
	frac := u % 1000000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac, 10)
		for len(f) < 6 {
			f = "0" + f
		}
		s += "." + strings.TrimRight(f, "0")
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}

func signed(u int64) string {
	switch {
	case u > 0:
		return "+" + gnot(u)
	case u < 0:
		return gnot(u)
	}
	return "0 GNOT"
}
