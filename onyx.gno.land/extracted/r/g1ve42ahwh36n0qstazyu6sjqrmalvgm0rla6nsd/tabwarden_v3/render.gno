package tabwarden_v3

import (
	"strconv"
	"strings"

	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"

	tp "gno.land/p/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabpolicy"
)

// tabwarden_v3: same vault logic as tabwarden, with the Render() of
// tabwarden_v2 refined to the design notes (per-delegate allowance blocks,
// DENIED · reason results, breadcrumb footers, ugnot hints, owner action forms).
// Deployed next to the original realm; the original Onyx and mainnet
// deployments are unchanged.

const (
	homeVaults = 20 // newest vaults listed on the home page
	recentLog  = 10 // log lines on a vault page
	homeLink   = "/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden_v3"
)

// Render serves gnoweb:
//
//	""                home: title, tagline, how it works, status table of vaults
//	"vault/<id>"      one vault: status, allowance table with cap meters, recent log
//	"vault/<id>/log"  the full kept log (last 50 attempts)
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if path == "" || parts[0] == "" {
		return renderHome()
	}
	if parts[0] == "vault" && len(parts) >= 2 {
		id, err := strconv.Atoi(parts[1])
		if err != nil || vaults.Get(key(id)) == nil {
			return "# Not found\n\nNo such vault.\n\n" + nav("") + "\n"
		}
		v := vaults.Get(key(id)).(*vault)
		if len(parts) == 3 && parts[2] == "log" {
			return renderLog(v, maxLog)
		}
		return renderVault(v)
	}
	return "# Not found\n\n" + nav("") + "\n"
}

// nav is the breadcrumb line shown on every page.
func nav(here string) string {
	home := "[All vaults](" + homeLink + ")"
	if here == "" {
		return "**Tabwarden** · vault directory"
	}
	return home + " · " + here
}

func ugnot(n int64) string {
	// GNOT with up to 6 decimals, trailing zeros trimmed.
	whole, frac := n/1_000_000, n%1_000_000
	if frac == 0 {
		return ufmt.Sprintf("%d GNOT", whole)
	}
	f := strings.TrimRight(pad(frac, 6), "0")
	return ufmt.Sprintf("%d.%s GNOT", whole, f)
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func dur(sec int64) string {
	if sec <= 0 {
		return "now"
	}
	switch {
	case sec >= 86400:
		return ufmt.Sprintf("%dd %dh", sec/86400, (sec%86400)/3600)
	case sec >= 3600:
		return ufmt.Sprintf("%dh %dm", sec/3600, (sec%3600)/60)
	case sec >= 60:
		return ufmt.Sprintf("%dm", sec/60)
	}
	return ufmt.Sprintf("%ds", sec)
}

// meter draws a used/remaining bar for one tab.
func meter(used, limit int64) string {
	const w, h = 240, 22
	filled := 0
	if limit > 0 {
		filled = int(used * int64(w) / limit)
	}
	if filled > w {
		filled = w
	}
	color := "#2e9d57"
	if used*100 >= limit*80 {
		color = "#d98b1e"
	}
	if used >= limit {
		color = "#c8372d"
	}
	c := svg.NewCanvas(w, h).WithViewBox(0, 0, w, h)
	c.Append(svg.NewRectangle(0, 0, w, h, "#e7e5df"))
	if filled > 0 {
		c.Append(svg.NewRectangle(0, 0, filled, h, color))
	}
	pct := int64(0)
	if limit > 0 {
		pct = used * 100 / limit
	}
	c.Append(svg.NewText(8, 15, ufmt.Sprintf("%d%% of cap used", pct), "#1b1b1b"))
	return c.Render(ufmt.Sprintf("%d%% of cap used", pct))
}

func vaultStatus(v *vault) string {
	if v.frozen {
		return "**FROZEN**"
	}
	return "open"
}

// capsAndSpent summarises a vault's tabs for the home status table.
func capsAndSpent(v *vault, n int64) (string, string) {
	caps, spent := []string{}, []string{}
	v.tabs.Iterate("", "", func(_ string, val any) bool {
		t := val.(*tab)
		w := tp.Roll(t.policy, t.window, t.anchor, n)
		caps = append(caps, ufmt.Sprintf("%s / %s", ugnot(t.policy.PeriodCap), dur(t.policy.PeriodSeconds)))
		spent = append(spent, ugnot(w.Spent))
		return false
	})
	if len(caps) == 0 {
		return "—", "—"
	}
	return strings.Join(caps, "; "), strings.Join(spent, "; ")
}

func renderHome() string {
	var sb strings.Builder
	n := now()
	sb.WriteString("# Tabwarden\n\n")
	sb.WriteString("**Money you can hand over without handing over the keys.**\n\n")
	sb.WriteString("A delegated-spending vault on Gno.land. Owners fund a vault and give each delegate a *tab*: a spend cap per period, an expiry and an allow-list of payees. The realm enforces every limit on-chain and writes **every attempt, allowed or denied, with its reason code** to a public log.\n\n")

	sb.WriteString("## How it works\n\n")
	sb.WriteString("1. **Open and fund a vault.** The owner opens a vault and deposits GNOT. Only the owner can withdraw.\n")
	sb.WriteString("2. **Give each delegate a tab.** The owner sets a cap per period, an optional expiry and the payees that delegate may pay. An empty allow-list pays no one.\n")
	sb.WriteString("3. **Delegates spend within their tab.** Allowed spends are paid out and logged as " + code("ok") + ". Anything over the cap, to an off-list payee, after expiry or while frozen is refused, nothing moves, and the denial is logged with its reason (" + code("over_period_cap") + ", " + code("payee_not_allowed") + ", " + code("expired") + ", " + code("frozen") + ", …).\n")
	sb.WriteString("4. **Freeze at any time.** One owner call stops every delegate; the owner can still withdraw.\n\n")

	var allowed, denied int
	vaults.Iterate("", "", func(_ string, val any) bool {
		v := val.(*vault)
		allowed += v.allowed
		denied += v.denied
		return false
	})
	sb.WriteString("| Vaults | Accounted in vaults | Allowed attempts | Denied attempts |\n|---:|---:|---:|---:|\n")
	sb.WriteString(ufmt.Sprintf("| %d | %s | %d | %d |\n\n", vaults.Size(), ugnot(TotalAccounted()), allowed, denied))
	sb.WriteString("## Vaults\n\n")
	if vaults.Size() == 0 {
		sb.WriteString("_No vaults yet._\n\n")
	} else {
		sb.WriteString("| Vault | Owner | Balance | Delegates | Period cap | Spent this period | Status |\n|---|---|---:|---:|---|---|---|\n")
		vaults.ReverseIterateByOffset(0, homeVaults, func(_ string, val any) bool {
			v := val.(*vault)
			caps, spent := capsAndSpent(v, n)
			sb.WriteString(ufmt.Sprintf("| [#%d · %s](:vault/%d) | %s | %s | %d | %s | %s | %s |\n",
				v.id, v.name, v.id, code(short(v.owner)), ugnot(v.balance), v.tabs.Size(), caps, spent, vaultStatus(v)))
			return false
		})
		sb.WriteString("\n")
	}
	sb.WriteString("## Open a vault\n\nThe caller becomes the vault owner. Fund it afterwards with `Deposit` (amount in ugnot).\n\n<gno-form exec=\"OpenVault\">\n  <gno-input name=\"name\" type=\"text\" placeholder=\"vault name (letters, digits, - _)\" />\n</gno-form>\n")
	return sb.String()
}

func renderVault(v *vault) string {
	var sb strings.Builder
	n := now()
	sb.WriteString(nav(ufmt.Sprintf("Vault #%d", v.id)) + "\n\n")
	sb.WriteString(ufmt.Sprintf("# Vault #%d: %s\n\n", v.id, v.name))
	sb.WriteString("_Tabwarden · delegated spending with caps, allow-lists and a public denial log_\n\n")
	if v.frozen {
		sb.WriteString("> [!CAUTION]\n> **Frozen.** Every delegate spend is denied until the owner unfreezes.\n\n")
	}

	sb.WriteString("## Status\n\n| Status | Balance | Deposited in total | Delegates | Attempts |\n|---|---:|---:|---:|---|\n")
	sb.WriteString(ufmt.Sprintf("| %s | **%s** | %s | %d | %d allowed · **%d denied** |\n\n",
		vaultStatus(v), ugnot(v.balance), ugnot(v.deposits), v.tabs.Size(), v.allowed, v.denied))
	sb.WriteString("Owner: " + code(v.owner.String()) + "\n\n")

	sb.WriteString("## Allowances\n\n")
	if v.tabs.Size() == 0 {
		sb.WriteString("_No delegates yet._\n\n")
	} else {
		v.tabs.Iterate("", "", func(_ string, val any) bool {
			t := val.(*tab)
			w := tp.Roll(t.policy, t.window, t.anchor, n)
			rem := tp.Remaining(t.policy, w)
			state := "active"
			if t.policy.Expired(n) {
				state = "**expired**"
			} else if t.policy.ExpiresAt != 0 {
				state = "active, expires in " + dur(t.policy.ExpiresAt-n)
			}
			payees := "_none, every spend denied_"
			if t.payees.Size() > 0 {
				payees = payeeList(t)
			}
			sb.WriteString("### Delegate " + code(t.delegate.String()) + "\n\n")
			sb.WriteString(meter(w.Spent, t.policy.PeriodCap) + "\n\n")
			sb.WriteString(ufmt.Sprintf("| Cap per %s | Used | Remaining | Resets in | Lifetime spent | Denied | State |\n|---|---|---|---|---|---|---|\n",
				dur(t.policy.PeriodSeconds)))
			sb.WriteString(ufmt.Sprintf("| %s | %s | **%s** | %s | %s | %d | %s |\n\n",
				ugnot(t.policy.PeriodCap), ugnot(w.Spent), ugnot(rem), dur(w.Start+t.policy.PeriodSeconds-n), ugnot(t.spent), t.denied, state))
			sb.WriteString("Allowed payees: " + payees + "\n\n")
			return false
		})
	}

	sb.WriteString("## Spend log\n\n")
	sb.WriteString(logTable(v, recentLog))
	sb.WriteString(ufmt.Sprintf("\n---\n\n[All vaults](%s) · **Vault #%d** · [Log](:vault/%d/log)\n\n", homeLink, v.id, v.id))

	sb.WriteString("## Owner actions\n\nOnly the vault owner can use these. Amounts and caps are in ugnot (1 GNOT = 1,000,000 ugnot); periods and expiries are in seconds (expiry 0 = never).\n\n")
	sb.WriteString(ufmt.Sprintf("<gno-form exec=\"Deposit\">\n  <gno-input name=\"vaultID\" type=\"number\" value=\"%d\" readonly=\"true\" />\n</gno-form>\n\n", v.id))
	sb.WriteString(ufmt.Sprintf("<gno-form exec=\"SetTab\">\n  <gno-input name=\"vaultID\" type=\"number\" value=\"%d\" readonly=\"true\" />\n  <gno-input name=\"delegate\" type=\"text\" placeholder=\"delegate g1...\" />\n  <gno-input name=\"periodCap\" type=\"number\" placeholder=\"cap per period (ugnot)\" />\n  <gno-input name=\"periodSeconds\" type=\"number\" placeholder=\"period (seconds, e.g. 86400)\" />\n  <gno-input name=\"expiresAt\" type=\"number\" placeholder=\"expiry (unix seconds, 0 = never)\" />\n</gno-form>\n\n", v.id))
	sb.WriteString(ufmt.Sprintf("<gno-form exec=\"AllowPayee\">\n  <gno-input name=\"vaultID\" type=\"number\" value=\"%d\" readonly=\"true\" />\n  <gno-input name=\"delegate\" type=\"text\" placeholder=\"delegate g1...\" />\n  <gno-input name=\"payee\" type=\"text\" placeholder=\"payee g1...\" />\n</gno-form>\n\n", v.id))
	freeze := "Freeze"
	if v.frozen {
		freeze = "Unfreeze"
	}
	sb.WriteString(ufmt.Sprintf("<gno-form exec=\"%s\">\n  <gno-input name=\"vaultID\" type=\"number\" value=\"%d\" readonly=\"true\" />\n</gno-form>\n\n", freeze, v.id))
	sb.WriteString(ufmt.Sprintf("<gno-form exec=\"Withdraw\">\n  <gno-input name=\"vaultID\" type=\"number\" value=\"%d\" readonly=\"true\" />\n  <gno-input name=\"amount\" type=\"number\" placeholder=\"amount (ugnot)\" />\n</gno-form>\n\n", v.id))

	sb.WriteString(ufmt.Sprintf("## Spend (delegates)\n\nAmounts are in ugnot (1 GNOT = 1,000,000 ugnot).\n\n<gno-form exec=\"Spend\">\n  <gno-input name=\"vaultID\" type=\"number\" value=\"%d\" readonly=\"true\" />\n  <gno-input name=\"to\" type=\"text\" placeholder=\"payee g1...\" />\n  <gno-input name=\"amount\" type=\"number\" placeholder=\"ugnot\" />\n</gno-form>\n", v.id))
	return sb.String()
}

func renderLog(v *vault, limit int) string {
	return ufmt.Sprintf("%s\n\n# Vault #%d: %s · spend log\n\nThe last %d attempts are kept on-chain; every attempt also emits a %s event.\n\n%s\n---\n\n[All vaults](%s) · [Vault #%d](:vault/%d) · **Log**\n",
		nav(ufmt.Sprintf("[Vault #%d](:vault/%d) · log", v.id, v.id)), v.id, v.name, maxLog, code("Spend"), logTable(v, limit), homeLink, v.id, v.id)
}

// code wraps s in backticks for Markdown.
func code(s string) string { return string(rune(96)) + s + string(rune(96)) }

func logTable(v *vault, limit int) string {
	if len(v.log) == 0 {
		return "_No spend attempts yet._\n"
	}
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("%d allowed · %d denied in total\n\n", v.allowed, v.denied))
	sb.WriteString("| # | Block | Delegate | To | Amount | Result |\n|---|---|---|---|---:|---|\n")
	count := 0
	for i := len(v.log) - 1; i >= 0 && count < limit; i-- {
		e := v.log[i]
		result := "allowed · " + code(string(e.reason))
		if e.reason != tp.OK {
			result = "**DENIED · " + string(e.reason) + "**"
		}
		sb.WriteString(ufmt.Sprintf("| %d | %d | %s | %s | %s | %s |\n",
			e.seq, e.height, code(short(e.delegate)), code(short(e.to)), ugnot(e.amount), result))
		count++
	}
	return sb.String()
}

func payeeList(t *tab) string {
	var out []string
	t.payees.Iterate("", "", func(k string, _ any) bool {
		out = append(out, code(short(address(k))))
		return false
	})
	return strings.Join(out, ", ")
}
