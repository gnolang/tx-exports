package tabwarden

import (
	"strconv"
	"strings"

	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"

	tp "gno.land/p/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabpolicy"
)

const (
	homeVaults = 20 // newest vaults listed on the home page
	recentLog  = 10 // log lines on a vault page
)

// Render serves gnoweb:
//
//	""             home: what this is and the newest vaults
//	"vault/<id>"   one vault: status, tabs with cap meters, recent log
//	"vault/<id>/log"  the full kept log (last 50 attempts)
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if path == "" || parts[0] == "" {
		return renderHome()
	}
	if parts[0] == "vault" && len(parts) >= 2 {
		id, err := strconv.Atoi(parts[1])
		if err != nil || vaults.Get(key(id)) == nil {
			return "# Not found\n\nNo such vault. [Back home](/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden)\n"
		}
		v := vaults.Get(key(id)).(*vault)
		if len(parts) == 3 && parts[2] == "log" {
			return renderLog(v, maxLog)
		}
		return renderVault(v)
	}
	return "# Not found\n"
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

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Tabwarden\n\n")
	sb.WriteString("**Money you can hand over without handing over the keys.** An owner funds a vault and gives each delegate a *tab*: a spend cap per period, an expiry and an allow-list of payees. The realm enforces the limits and logs every attempt, including every denial, with its reason. One call freezes the vault.\n\n")
	sb.WriteString(ufmt.Sprintf("Vaults: **%d** · Accounted in vaults: **%s**\n\n", vaults.Size(), ugnot(TotalAccounted())))
	if vaults.Size() == 0 {
		sb.WriteString("_No vaults yet._\n\n")
	} else {
		sb.WriteString("| Vault | Name | Balance | Tabs | Allowed | Denied | Status |\n|---|---|---|---|---|---|---|\n")
		vaults.ReverseIterateByOffset(0, homeVaults, func(_ string, val any) bool {
			v := val.(*vault)
			status := "open"
			if v.frozen {
				status = "**FROZEN**"
			}
			sb.WriteString(ufmt.Sprintf("| [#%d](:vault/%d) | %s | %s | %d | %d | %d | %s |\n",
				v.id, v.id, v.name, ugnot(v.balance), v.tabs.Size(), v.allowed, v.denied, status))
			return false
		})
		sb.WriteString("\n")
	}
	sb.WriteString("## Open a vault\n\n<gno-form exec=\"OpenVault\">\n  <gno-input name=\"name\" type=\"text\" placeholder=\"vault name (letters, digits, - _)\" />\n</gno-form>\n")
	return sb.String()
}

func renderVault(v *vault) string {
	var sb strings.Builder
	n := now()
	sb.WriteString(ufmt.Sprintf("# Vault #%d: %s\n\n", v.id, v.name))
	if v.frozen {
		sb.WriteString("> [!CAUTION]\n> **Frozen.** Every delegate spend is denied until the owner unfreezes.\n\n")
	}
	sb.WriteString(ufmt.Sprintf("- Owner: `%s`\n- Balance: **%s** (deposited %s in total)\n- Attempts: %d allowed, **%d denied**\n\n",
		v.owner.String(), ugnot(v.balance), ugnot(v.deposits), v.allowed, v.denied))

	sb.WriteString("## Tabs\n\n")
	if v.tabs.Size() == 0 {
		sb.WriteString("_No delegates yet._\n\n")
	}
	v.tabs.Iterate("", "", func(_ string, val any) bool {
		t := val.(*tab)
		w := tp.Roll(t.policy, t.window, t.anchor, n)
		rem := tp.Remaining(t.policy, w)
		sb.WriteString(ufmt.Sprintf("### Delegate `%s`\n\n", t.delegate.String()))
		sb.WriteString(meter(w.Spent, t.policy.PeriodCap) + "\n\n")
		state := "active"
		if t.policy.Expired(n) {
			state = "**expired**"
		} else if t.policy.ExpiresAt != 0 {
			state = "active, expires in " + dur(t.policy.ExpiresAt-n)
		}
		sb.WriteString(ufmt.Sprintf("| Cap per %s | Used | Remaining | Resets in | Lifetime spent | Denied | State |\n|---|---|---|---|---|---|---|\n",
			dur(t.policy.PeriodSeconds)))
		sb.WriteString(ufmt.Sprintf("| %s | %s | **%s** | %s | %s | %d | %s |\n\n",
			ugnot(t.policy.PeriodCap), ugnot(w.Spent), ugnot(rem), dur(w.Start+t.policy.PeriodSeconds-n), ugnot(t.spent), t.denied, state))
		if t.payees.Size() == 0 {
			sb.WriteString("Allowed payees: _none, so every spend is denied_\n\n")
		} else {
			sb.WriteString("Allowed payees: " + payeeList(t) + "\n\n")
		}
		return false
	})

	sb.WriteString(ufmt.Sprintf("## Recent attempts\n\n"))
	sb.WriteString(logTable(v, recentLog))
	sb.WriteString(ufmt.Sprintf("\n[Full log](:vault/%d/log) · [All vaults](/r/g1ve42ahwh36n0qstazyu6sjqrmalvgm0rla6nsd/tabwarden)\n\n", v.id))

	sb.WriteString(ufmt.Sprintf("## Spend from this vault (delegates)\n\n<gno-form exec=\"Spend\">\n  <gno-input name=\"vaultID\" type=\"number\" value=\"%d\" readonly=\"true\" />\n  <gno-input name=\"to\" type=\"text\" placeholder=\"payee g1...\" />\n  <gno-input name=\"amount\" type=\"number\" placeholder=\"ugnot\" />\n</gno-form>\n", v.id))
	return sb.String()
}

func renderLog(v *vault, limit int) string {
	return ufmt.Sprintf("# Vault #%d: log\n\nThe last %d attempts are kept on-chain; every attempt also emits a `Spend` event.\n\n%s\n[Back to vault](:vault/%d)\n",
		v.id, maxLog, logTable(v, limit), v.id)
}

func logTable(v *vault, limit int) string {
	if len(v.log) == 0 {
		return "_No spend attempts yet._\n"
	}
	var sb strings.Builder
	sb.WriteString("| # | Block | Delegate | To | Amount | Result |\n|---|---|---|---|---|---|\n")
	count := 0
	for i := len(v.log) - 1; i >= 0 && count < limit; i-- {
		e := v.log[i]
		result := "allowed"
		if e.reason != tp.OK {
			result = "**DENIED: " + string(e.reason) + "**"
		}
		sb.WriteString(ufmt.Sprintf("| %d | %d | `%s` | `%s` | %s | %s |\n",
			e.seq, e.height, short(e.delegate), short(e.to), ugnot(e.amount), result))
		count++
	}
	return sb.String()
}

func payeeList(t *tab) string {
	var out []string
	t.payees.Iterate("", "", func(k string, _ any) bool {
		out = append(out, "`"+short(address(k))+"`")
		return false
	})
	return strings.Join(out, ", ")
}
