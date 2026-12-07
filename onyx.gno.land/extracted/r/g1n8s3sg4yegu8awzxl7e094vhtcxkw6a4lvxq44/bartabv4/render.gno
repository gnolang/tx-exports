package bartabv4

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/r/nt/grc20reg/v0"
)

var (
	selfPath string       // gno.land/r/<ns>/bartab, read at deploy
	selfURL  string       // /r/<ns>/bartab
	self     txlink.Realm // action links always point at this realm, whoever renders
)

func init() {
	selfPath = unsafe.CurrentRealm().PkgPath()
	selfURL = strings.TrimPrefix(selfPath, "gno.land")
	self = txlink.Realm(selfPath)
}

// Render: "" = the tavern front page; "tab/<id>" = one tab.
func Render(path string) string {
	if strings.HasPrefix(path, "tab/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "tab/"))
		if err != nil || id < 1 || id > len(tabs) {
			return "# No such tab\n\n[Back to the bar](" + selfURL + ")\n"
		}
		return renderTab(tabs[id-1])
	}
	return renderHome()
}

func renderHome() string {
	var served, cut, held, open, swaps int
	var paid int64
	tokenPaid := map[string]int64{}
	var tokenOrder []string
	for _, t := range tabs {
		served += t.Served
		cut += t.CutOff
		held += t.Held
		swaps += t.Swapped
		if t.Token == "" {
			paid += t.Paid
		} else {
			if _, ok := tokenPaid[t.Token]; !ok {
				tokenOrder = append(tokenOrder, t.Token)
			}
			tokenPaid[t.Token] += t.Paid
		}
		if !t.Closed {
			open++
		}
	}
	var b strings.Builder
	b.WriteString("# Bar Tab\n\n")
	b.WriteString("**Give your AI agent a tab, not your wallet.**\n\n")
	b.WriteString(renderLive())
	b.WriteString("## How it works\n\n")
	b.WriteString("You open a tab with GNOT or a GRC20 token (wugnot, GNS, any token in the grc20 registry) and name your agent's address. The agent orders payments, and on a token tab it can order a Gnoswap swap too. The barkeep (this realm) checks every order against your rules before a coin moves:\n\n")
	b.WriteString("- a cap per payment and a cap per day; over either, the order waits for you;\n")
	b.WriteString("- an allowlist of payees; anyone else is refused;\n")
	b.WriteString("- a hold on new or changed payee addresses, the classic invoice-fraud move;\n")
	b.WriteString("- an expiry, and the session key's own expiry;\n")
	b.WriteString("- swaps only into tokens you allowed, with a minimum no lower than the router's own on-chain quote minus your slippage limit; what is bought goes straight to you, never to the agent;\n")
	b.WriteString("- **Freeze**: one call and the agent is cut off, pending orders cancelled.\n\n")
	b.WriteString("Every decision, refusals included, is written to the tab's ledger below.\n\n")
	b.WriteString("## Totals across all " + strconv.Itoa(len(tabs)) + " tabs\n\n")
	b.WriteString("These add up every tab on this realm, closed ones included; each tab's own ledger is on its page. ")
	b.WriteString("Orders held are waiting for the tab owner's approval (over a cap, or a new payee address still in its hold period); ")
	b.WriteString("orders cut off were refused for a hard rule (not a payee, frozen, expired, not enough on the tab) and moved no coins.\n\n")
	b.WriteString("| Tabs open | Orders served, all tabs | of them swaps | Orders held | Orders cut off | Paid out of GNOT tabs |\n|---:|---:|---:|---:|---:|---:|\n")
	b.WriteString("| " + strconv.Itoa(open) + " | " + strconv.Itoa(served) + " | " + strconv.Itoa(swaps) + " | " + strconv.Itoa(held) + " | " + strconv.Itoa(cut) + " | " + gnot(paid) + " |\n\n")
	for _, k := range tokenOrder {
		b.WriteString("Paid out of " + symbol(k) + " tabs (payments and swaps): " + amountIn(k, tokenPaid[k]) + "\n\n")
	}
	if len(tabs) > 0 {
		b.WriteString("## Tabs\n\n")
		for i := len(tabs) - 1; i >= 0 && i >= len(tabs)-20; i-- {
			t := tabs[i]
			b.WriteString("- [Tab " + strconv.Itoa(t.ID) + "](" + selfURL + ":tab/" + strconv.Itoa(t.ID) + "): " + status(t) + ", balance " + money(t, t.State.Balance) + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("## Open a tab\n\n[OpenTab](" + self.Call("OpenTab") + "): agent address, per-payment cap, daily cap, payee hold (seconds), expiry (unix, 0 = never); send the GNOT to put on the tab.\n\n" +
		"[OpenTokenTab](" + self.Call("OpenTokenTab") + "): the same with a GRC20 token: its registry key (e.g. `gno.land/r/gnoland/wugnot.wugnot`) and the amount; approve this realm (`" + selfAddr() + "`) for it on the token's realm first.\n")
	return b.String()
}

func renderTab(t *Tab) string {
	id := strconv.Itoa(t.ID)
	var b strings.Builder
	b.WriteString("# Tab " + id + ": " + status(t) + "\n\n")
	b.WriteString("[Back to the bar](" + selfURL + ")\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Owner | `" + t.Owner.String() + "` |\n")
	b.WriteString("| Agent | `" + t.Agent.String() + "` |\n")
	unit := "GNOT (ugnot)"
	if t.Token != "" {
		unit = t.Token
	}
	b.WriteString("| Unit | " + unit + " |\n")
	b.WriteString("| Balance | " + money(t, t.State.Balance) + " |\n")
	spent := int64(0)
	if t.State.SpentDay == time.Now().Unix()/86400 {
		spent = t.State.SpentToday
	}
	b.WriteString("| Spent today (UTC day " + utcDay() + ", resets at 00:00 UTC) | " + money(t, spent) + " of " + money(t, t.Policy.DailyCap) + " " + bar(spent, t.Policy.DailyCap) + " |\n")
	b.WriteString("| Per payment | up to " + money(t, t.Policy.PerPayment) + " without approval |\n")
	b.WriteString("| Payee hold | " + strconv.FormatInt(t.Policy.PayeeHoldSecs, 10) + " s |\n")
	exp := "never"
	if t.Policy.ExpiresAt > 0 {
		exp = when(t.Policy.ExpiresAt)
	}
	b.WriteString("| Expires | " + exp + " |\n\n")
	if !t.Closed {
		if t.State.Frozen {
			b.WriteString("**Frozen.** [Unfreeze](" + self.Call("Unfreeze", "tabID", id) + ")\n\n")
		} else {
			b.WriteString("[**Freeze this tab**](" + self.Call("Freeze", "tabID", id) + ") · ")
			if t.Token == "" {
				b.WriteString("[Top up](" + self.Call("TopUp", "tabID", id) + ") · ")
			} else {
				b.WriteString("[Top up](" + self.Call("TopUpToken", "tabID", id) + ") · ")
				b.WriteString("[Allow a swap](" + self.Call("AllowSwap", "tabID", id) + ") · ")
			}
			b.WriteString("[Add or change a payee](" + self.Call("SetPayee", "tabID", id) + ") · ")
			b.WriteString("[Close and refund](" + self.Call("CloseTab", "tabID", id) + ")\n\n")
		}
	}
	b.WriteString("## Payees\n\n")
	if len(t.Policy.Payees) == 0 {
		b.WriteString("None yet: every order is refused until you add one.\n\n")
	} else {
		b.WriteString("| Name | Address | Usable |\n|---|---|---|\n")
		n := time.Now().Unix()
		for _, p := range t.Policy.Payees {
			u := "now"
			if p.UsableAt > n {
				u = "on hold until " + when(p.UsableAt)
			}
			b.WriteString("| " + p.Name + " | `" + p.Addr.String() + "` | " + u + " |\n")
		}
		b.WriteString("\n")
	}
	if t.Token != "" {
		b.WriteString("## Swaps the agent may order\n\n")
		if len(t.SwapOuts) == 0 {
			b.WriteString("None: every swap order is refused until you allow a token.\n\n")
		} else {
			b.WriteString("| Buys | Minimum may be under the router's quote by at most |\n|---|---|\n")
			for k, v := range t.SwapOuts {
				b.WriteString("| " + k + " | " + strconv.FormatInt(v, 10) + " bps |\n")
			}
			b.WriteString("\nSwaps also need the router `" + routerAddr.String() + "` as a payee; what is bought goes to the owner.\n\n")
		}
	}
	pending := len(t.Pending)
	b.WriteString("## Waiting for you (" + strconv.Itoa(pending) + ")\n\n")
	if pending > 0 {
		b.WriteString("| # | To | Amount | Why held | |\n|---|---|---:|---|---|\n")
		for _, pid := range t.Pending {
			h := t.Holds[pid-1]
			hid := strconv.Itoa(h.ID)
			to := who(h.Payee, h.To)
			if h.Kind == "swap" {
				to = "swap for " + symbol(h.OutToken) + " (min " + strconv.FormatInt(h.MinOut, 10) + ")"
			}
			b.WriteString("| " + hid + " | " + to + " | " + money(t, h.Amount) + " | " + strings.TrimPrefix(outcome("hold:"+h.Reason), "⏸ held: ") + " | [Approve](" +
				self.Call("Approve", "tabID", id, "holdID", hid) + ") · [Reject](" + self.Call("Reject", "tabID", id, "holdID", hid) + ") |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("## Ledger (newest first)\n\n")
	for i := len(t.Ledger) - 1; i >= 0 && i >= len(t.Ledger)-20; i-- {
		b.WriteString(ledgerLine(t, t.Ledger[i]) + "\n")
	}
	return b.String()
}

func ledgerLine(t *Tab, e Entry) string {
	line := "- `" + clock(e.Time) + "` **" + e.Action + "**"
	if e.Amount != 0 {
		line += " " + money(t, e.Amount)
	}
	if e.To != "" {
		line += " → " + who(e.Payee, e.To)
	}
	line += ": " + outcome(e.Decision)
	if e.Note != "" {
		line += " · _" + esc(e.Note) + "_"
	}
	return line
}

// renderLive opens the front page on what the barkeep just did: the newest tab with a ledger, its spend bar and its last 6 decisions.
func renderLive() string {
	var t *Tab
	for i := len(tabs) - 1; i >= 0; i-- {
		if len(tabs[i].Ledger) > 0 {
			t = tabs[i]
			break
		}
	}
	if t == nil {
		return ""
	}
	id := strconv.Itoa(t.ID)
	spent := int64(0)
	if t.State.SpentDay == time.Now().Unix()/86400 {
		spent = t.State.SpentToday
	}
	var b strings.Builder
	b.WriteString("## Live on this realm now\n\n")
	b.WriteString("[Tab " + id + "](" + selfURL + ":tab/" + id + "), " + status(t) + ". Spent today (UTC day " + utcDay() + ") " + money(t, spent) + " of " + money(t, t.Policy.DailyCap) + " " + bar(spent, t.Policy.DailyCap) +
		" · " + strconv.Itoa(len(t.Pending)) + " waiting for the owner\n\n")
	for i := len(t.Ledger) - 1; i >= 0 && i >= len(t.Ledger)-6; i-- {
		b.WriteString(ledgerLine(t, t.Ledger[i]) + "\n")
	}
	b.WriteString("\n[Full ledger of tab " + id + "](" + selfURL + ":tab/" + id + ")\n\n")
	return b.String()
}

var reasonWords = map[string]string{
	"frozen": "tab frozen", "policy-expired": "tab expired", "session-expired": "session expired", "bad-amount": "bad amount",
	"unknown-payee": "not a payee", "insufficient-balance": "not enough on the tab", "overflow": "overflow",
	"payee-hold": "new payee address", "over-per-payment": "over the per-payment cap", "over-daily-cap": "over the daily cap",
	"closed": "tab closed", "too-many-pending": "20 orders already wait for you",
	"not-a-token-tab": "swaps need a token tab", "swap-not-allowed": "token not on the swap list", "bad-fee": "no such fee tier",
	"no-min-out": "no minimum output", "no-quote": "no router quote", "min-out-below-quote": "minimum below the router's quote", "quote-below-min-out": "the pool can't fill the minimum now",
	"router-is-for-swaps": "the router is paid by swaps only",
}

// outcome turns a ledger decision into words: allow -> paid, hold:<r> -> held, deny:<r> -> refused.
func outcome(d string) string {
	kind, reason := d, ""
	if i := strings.Index(d, ":"); i > 0 {
		kind, reason = d[:i], d[i+1:]
	}
	if w, ok := reasonWords[reason]; ok {
		reason = w
	}
	switch kind {
	case "allow":
		return "✅ paid"
	case "hold":
		return "⏸ held: " + reason
	case "deny":
		return "⛔ refused: " + reason
	}
	return d
}

func clock(t int64) string { return time.Unix(t, 0).UTC().Format("01-02 15:04:05") }

func status(t *Tab) string {
	switch {
	case t.Closed:
		return "closed"
	case t.State.Frozen:
		return "frozen"
	}
	return "open"
}

func who(name string, a address) string {
	s := a.String()
	short := s
	if len(s) > 12 {
		short = s[:8] + "…" + s[len(s)-4:]
	}
	if name != "" {
		return name + " (`" + short + "`)"
	}
	return "`" + short + "`"
}

// money formats an amount in the tab's own unit.
func money(t *Tab, u int64) string {
	if t.Token == "" {
		return gnot(u)
	}
	return amountIn(t.Token, u)
}

// amountIn formats base units of a registered token with its decimals and symbol.
func amountIn(key string, u int64) string {
	tok := grc20reg.Get(key)
	if tok == nil {
		return strconv.FormatInt(u, 10) + " " + symbol(key)
	}
	d := tok.GetDecimals()
	s := strconv.FormatInt(u, 10)
	if d > 0 {
		for len(s) <= d {
			s = "0" + s
		}
		whole, frac := s[:len(s)-d], strings.TrimRight(s[len(s)-d:], "0")
		s = whole
		if frac != "" {
			s += "." + frac
		}
	}
	return s + " " + tok.GetSymbol()
}

func selfAddr() string { return chain.PackageAddress(selfPath).String() }

// gnot formats ugnot as GNOT with up to 6 decimals.
func gnot(u int64) string {
	whole := strconv.FormatInt(u/1_000_000, 10)
	frac := u % 1_000_000
	if frac == 0 {
		return whole + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	return whole + "." + strings.TrimRight(f, "0") + " GNOT"
}

func bar(v, max int64) string {
	if max <= 0 {
		return ""
	}
	n := int(v * 10 / max)
	if n > 10 {
		n = 10
	}
	return "`" + strings.Repeat("█", n) + strings.Repeat("░", 10-n) + "`"
}

func when(t int64) string { return time.Unix(t, 0).UTC().Format("2006-01-02 15:04:05") }

// utcDay is the current UTC day the daily cap counts against; payments on earlier days stay in the ledger only.
func utcDay() string { return time.Now().UTC().Format("2006-01-02") }

func esc(s string) string {
	return strings.NewReplacer("|", "\\|", "\n", " ", "[", "\\[", "]", "\\]", "<", "&lt;").Replace(s)
}
