package bartabv5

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
		b.WriteString("Paid out of " + symbol(k) + " tabs (payments and swaps): " + units(k, tokenPaid[k]) + "\n\n")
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
	if t.Token == wugnotKey {
		unit = "wugnot, wrapped GNOT: amounts are shown in GNOT (1 GNOT = 1,000,000 wugnot) · `" + t.Token + "`"
	} else if t.Token != "" {
		unit = symbol(t.Token) + " · `" + t.Token + "`"
		if tok := grc20reg.Get(t.Token); tok != nil {
			unit += " · " + strconv.Itoa(tok.GetDecimals()) + " decimals"
		}
	}
	b.WriteString("| Unit | " + unit + " |\n")
	b.WriteString("| Balance | " + money(t, t.State.Balance) + " |\n")
	spent := int64(0)
	if t.State.SpentDay == time.Now().Unix()/86400 {
		spent = t.State.SpentToday
	}
	b.WriteString("| Spent today (UTC day " + utcDay() + ", resets at 00:00 UTC) | " + money(t, spent) + " of " + money(t, t.Policy.DailyCap) + " " + bar(spent, t.Policy.DailyCap) + " |\n")
	b.WriteString("| Per payment | up to " + money(t, t.Policy.PerPayment) + " without approval |\n")
	hold := duration(t.Policy.PayeeHoldSecs) + " before a new or changed payee address can be paid without you"
	if !t.Closed {
		hold += " · [change](" + self.Call("SetPayeeHold", "tabID", id) + ")"
	}
	b.WriteString("| Payee hold | " + hold + " |\n")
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
			for _, k := range swapKeys(t) {
				b.WriteString("| " + symbol(k) + " `" + k + "` | " + strconv.FormatInt(t.SwapOuts[k], 10) + " bps (" + pct(t.SwapOuts[k]) + ") |\n")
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
				to = "swap for " + symbol(h.OutToken) + via(h.Route) + " (min " + units(h.OutToken, h.MinOut) + ")"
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
	return units(t.Token, u)
}

// units formats base units of a registered token with its decimals and symbol: 4172117 GNS units -> "4.172117 GNS".
// wugnot declares 0 decimals but is GNOT wrapped 1:1 (1 wugnot = 1 ugnot), so it is shown in GNOT: "2.5 GNOT (wugnot)".
func units(key string, u int64) string {
	if key == wugnotKey {
		return strings.TrimSuffix(gnot(u), " GNOT") + " GNOT (wugnot)"
	}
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

const wugnotKey = "gno.land/r/gnoland/wugnot.wugnot"

// duration: 86400 -> "24 h", 90 -> "90 s", 5400 -> "90 min".
func duration(s int64) string {
	switch {
	case s == 0:
		return "none"
	case s%3600 == 0:
		return strconv.FormatInt(s/3600, 10) + " h"
	case s%60 == 0 && s >= 600:
		return strconv.FormatInt(s/60, 10) + " min"
	}
	return strconv.FormatInt(s, 10) + " s"
}

// pct: 100 bps -> "1%", 25 -> "0.25%".
func pct(bps int64) string {
	w, f := strconv.FormatInt(bps/100, 10), bps%100
	if f == 0 {
		return w + "%"
	}
	fs := strconv.FormatInt(f+100, 10)[1:]
	return w + "." + strings.TrimRight(fs, "0") + "%"
}

// swapKeys lists a tab's swap tokens sorted, so the page and TabInfo never reorder between renders.
func swapKeys(t *Tab) []string {
	var ks []string
	for k := range t.SwapOuts {
		i := len(ks)
		ks = append(ks, k)
		for i > 0 && ks[i-1] > k {
			ks[i] = ks[i-1]
			i--
		}
		ks[i] = k
	}
	return ks
}

// ---------- TabInfo: the same tab as JSON, for apps (the owner web app reads it with vm/qeval)

// TabInfo returns one tab as JSON: settings, payees, swap list, the holds waiting for the owner and the newest 20 ledger
// lines (newest first). Amounts are integer base units of the tab's token; "decimals" says how to show them.
func TabInfo(tabID int) string {
	t := getTab(tabID)
	sym, dec := "GNOT", 6
	if t.Token == wugnotKey {
		sym = "wugnot"
	} else if t.Token != "" {
		sym = symbol(t.Token)
		if tok := grc20reg.Get(t.Token); tok != nil {
			sym, dec = tok.GetSymbol(), tok.GetDecimals()
		}
	}
	n := time.Now().Unix()
	spent := int64(0)
	if t.State.SpentDay == n/86400 {
		spent = t.State.SpentToday
	}
	var b strings.Builder
	b.WriteString("{" + jn("id", int64(t.ID)) + "," + js("owner", t.Owner.String()) + "," + js("agent", t.Agent.String()) + "," +
		js("token", t.Token) + "," + js("symbol", sym) + "," + jn("decimals", int64(dec)) + "," + jn("balance", t.State.Balance) + "," +
		jn("spentToday", spent) + "," + jn("dailyCap", t.Policy.DailyCap) + "," + jn("perPayment", t.Policy.PerPayment) + "," +
		jn("payeeHoldSecs", t.Policy.PayeeHoldSecs) + "," + jn("expiresAt", t.Policy.ExpiresAt) + "," +
		jb("frozen", t.State.Frozen) + "," + jb("closed", t.Closed) + "," + jn("now", n) + `,"payees":[`)
	for i, p := range t.Policy.Payees {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("{" + js("name", p.Name) + "," + js("addr", p.Addr.String()) + "," + jn("usableAt", p.UsableAt) + "}")
	}
	b.WriteString(`],"swapOuts":[`)
	for i, k := range swapKeys(t) {
		if i > 0 {
			b.WriteString(",")
		}
		d := 0
		if tok := grc20reg.Get(k); tok != nil {
			d = tok.GetDecimals()
		}
		b.WriteString("{" + js("token", k) + "," + js("symbol", symbol(k)) + "," + jn("decimals", int64(d)) + "," + jn("maxSlipBps", t.SwapOuts[k]) + "}")
	}
	b.WriteString(`],"pending":[`)
	for i, pid := range t.Pending {
		h := t.Holds[pid-1]
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("{" + jn("id", int64(h.ID)) + "," + js("kind", h.Kind) + "," + js("to", h.To.String()) + "," + js("payee", h.Payee) + "," +
			jn("amount", h.Amount) + "," + js("outToken", h.OutToken) + "," + js("route", h.Route) + "," + jn("minOut", h.MinOut) + "," +
			js("reason", h.Reason) + "," + js("memo", h.Memo) + "," + jn("created", h.Created) + "}")
	}
	b.WriteString(`],"ledger":[`)
	for i := len(t.Ledger) - 1; i >= 0 && i >= len(t.Ledger)-20; i-- {
		e := t.Ledger[i]
		if i < len(t.Ledger)-1 {
			b.WriteString(",")
		}
		b.WriteString("{" + jn("seq", int64(e.Seq)) + "," + jn("time", e.Time) + "," + js("actor", e.Actor.String()) + "," + js("action", e.Action) + "," +
			jn("amount", e.Amount) + "," + js("to", e.To.String()) + "," + js("payee", e.Payee) + "," + js("decision", e.Decision) + "," + js("note", e.Note) + "}")
	}
	b.WriteString("]}")
	return b.String()
}

func jn(k string, v int64) string { return `"` + k + `":` + strconv.FormatInt(v, 10) }

func jb(k string, v bool) string {
	if v {
		return `"` + k + `":true`
	}
	return `"` + k + `":false`
}

func js(k, v string) string { return `"` + k + `":` + jsonStr(v) }

// jsonStr quotes s as a JSON string: quotes, backslashes and control characters escaped, everything else as is.
func jsonStr(s string) string {
	const hex = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c < 0x20 || c == 0x7f:
			b.WriteString("\\u00")
			b.WriteByte(hex[c>>4])
			b.WriteByte(hex[c&15])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
