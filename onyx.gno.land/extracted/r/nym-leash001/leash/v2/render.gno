package leash

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-leash001/allowance"
)

func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	route, arg, _ := strings.Cut(path, "/")
	addr := address(arg)
	if !addr.IsValid() {
		return renderNotFound()
	}
	switch route {
	case "owner":
		return renderOwner(addr)
	case "agent":
		return renderAgent(addr)
	}
	return renderNotFound()
}

func renderHome() string {
	owners := map[string]bool{}
	totals := map[string]int64{}
	vaults.Iterate("", "", func(owner string, v any) bool {
		if v.(int64) > 0 {
			owners[owner] = true
			totals[ugnot] += v.(int64)
		}
		return false
	})
	tokenBals.Iterate("", "", func(key string, v any) bool {
		owner, tokenKey, _ := strings.Cut(key, "|")
		if v.(int64) > 0 {
			owners[owner] = true
			totals[tokenKey] += v.(int64)
		}
		return false
	})

	var b strings.Builder
	b.WriteString("# Leash\n\n")
	b.WriteString("A vault for AI agent spending. An owner deposits GNOT or a listed token and gives each agent an allowance: ")
	b.WriteString("a limit per period, with an optional per-transfer cap, expiry and recipient list. ")
	b.WriteString("An agent can only pay out through `Spend`, which refuses anything over its allowance.\n\n")
	b.WriteString("- Owners: " + strconv.Itoa(len(owners)) + "\n")
	b.WriteString("- Agents: " + strconv.Itoa(agentOwner.Size()) + "\n\n")
	b.WriteString("## Deposits\n\n")
	b.WriteString("| Token | Amount | Base units |\n|---|---|---|\n")
	for _, tokenKey := range tokenKeys() {
		b.WriteString(amountRow(tokenKey, totals[tokenKey]))
	}
	b.WriteString("\n## Pages\n\n")
	b.WriteString("- `:owner/<address>`: an owner's balances and agents\n")
	b.WriteString("- `:agent/<address>`: an agent's allowances and what is left this window\n")
	return b.String()
}

func renderOwner(owner address) string {
	var b strings.Builder
	b.WriteString("# Owner " + owner.String() + "\n\n")
	b.WriteString("[Leash home](" + realmLink("") + ")\n\n")

	b.WriteString("## Balances\n\n")
	var rows string
	hasBalance := false
	for _, tokenKey := range tokenKeys() {
		bal := balanceOf(owner, tokenKey)
		hasBalance = hasBalance || bal > 0
		rows += amountRow(tokenKey, bal)
	}
	if hasBalance {
		b.WriteString("| Token | Amount | Base units |\n|---|---|---|\n" + rows)
	} else {
		b.WriteString("No balances.\n")
	}

	b.WriteString("\n## Agents\n\n")
	hasAgent := false
	agentOwner.Iterate("", "", func(agent string, o any) bool {
		if o.(address) == owner {
			hasAgent = true
			b.WriteString("- " + addrLink("agent", agent) + "\n")
		}
		return false
	})
	if !hasAgent {
		b.WriteString("No agents.\n")
	}
	return b.String()
}

func renderAgent(agent address) string {
	var b strings.Builder
	b.WriteString("# Agent " + agent.String() + "\n\n")
	if owner, ok := ownerOf(agent); ok {
		b.WriteString("Owner: " + addrLink("owner", owner.String()) + "\n\n")
	}
	now := time.Now().Unix()
	found := false
	for _, tokenKey := range tokenKeys() {
		v := allowances.Get(allowKey(agent, tokenKey))
		if v == nil {
			continue
		}
		found = true
		b.WriteString(allowanceSection(v.(*Allowance), now))
	}
	if !found {
		b.WriteString("No allowances.\n")
	}
	return b.String()
}

// allowanceSection computes the window the way GetAllowance does, so this page and the MCP server agree.
func allowanceSection(a *Allowance, now int64) string {
	symbol, decimals := tokenMeta(a.TokenKey)
	w := allowance.Roll(a.Window, now, a.PeriodSec)
	remaining := allowance.Remaining(w, now, a.PeriodSec, a.PerPeriod)

	var b strings.Builder
	b.WriteString("## " + symbol + "\n\n")
	b.WriteString("| | Amount | Base units |\n|---|---|---|\n")
	b.WriteString(row("Per period", a.PerPeriod, decimals))
	b.WriteString(row("Spent this window", w.Spent, decimals))
	b.WriteString(row("Remaining", remaining, decimals))
	if a.PerTxCap == 0 {
		b.WriteString("| Per-transfer cap | none | |\n")
	} else {
		b.WriteString(row("Per-transfer cap", a.PerTxCap, decimals))
	}
	b.WriteString("\n- Period: " + strconv.FormatInt(a.PeriodSec, 10) + " seconds\n")
	b.WriteString("- Window ends: " + formatTime(allowance.End(w, now, a.PeriodSec)) + "\n")
	if a.ExpiresAt == 0 {
		b.WriteString("- Expires: none\n")
	} else {
		b.WriteString("- Expires: " + formatTime(a.ExpiresAt) + "\n")
	}
	if len(a.Recipients) == 0 {
		b.WriteString("- Recipients: any\n")
	} else {
		list := make([]string, len(a.Recipients))
		for i, r := range a.Recipients {
			list[i] = "`" + r.String() + "`"
		}
		b.WriteString("- Recipients: " + strings.Join(list, ", ") + "\n")
	}
	b.WriteString("- Status: " + status(a, now, remaining) + "\n\n")
	return b.String()
}

// status covers the realm-side states only; "paused" lives in the web app's database.
func status(a *Allowance, now, remaining int64) string {
	switch {
	case a.ExpiresAt != 0 && now >= a.ExpiresAt:
		return "expired"
	case remaining == 0:
		return "limit reached"
	}
	return "active"
}

func renderNotFound() string {
	return "# Not found\n\nPages: [home](" + realmLink("") + "), `:owner/<address>`, `:agent/<address>`.\n"
}

// tokenKeys lists "ugnot" first, then the listed GRC20 keys in tree order.
func tokenKeys() []string {
	keys := []string{ugnot}
	tokens.Iterate("", "", func(tokenKey string, _ any) bool {
		keys = append(keys, tokenKey)
		return false
	})
	return keys
}

func tokenMeta(tokenKey string) (symbol string, decimals int) {
	if tokenKey == ugnot {
		return "GNOT", 6
	}
	tok := mustToken(tokenKey)
	return tok.GetSymbol(), tok.GetDecimals()
}

func amountRow(tokenKey string, base int64) string {
	symbol, decimals := tokenMeta(tokenKey)
	return row(symbol, base, decimals)
}

func row(label string, base int64, decimals int) string {
	return "| " + label + " | " + formatAmount(base, decimals) + " | " + strconv.FormatInt(base, 10) + " |\n"
}

func realmLink(subpath string) string {
	link := strings.TrimPrefix(pkgPath, "gno.land")
	if subpath != "" {
		link += ":" + subpath
	}
	return link
}

func addrLink(route, addr string) string {
	return "[" + addr + "](" + realmLink(route+"/"+addr) + ")"
}

func formatTime(unix int64) string {
	return strconv.FormatInt(unix, 10) + " (" + time.Unix(unix, 0).UTC().Format("2006-01-02 15:04:05") + " UTC)"
}

// formatAmount writes base units as a decimal with trailing zeros trimmed; base must not be negative.
func formatAmount(base int64, decimals int) string {
	s := strconv.FormatInt(base, 10)
	if decimals <= 0 {
		return s
	}
	if len(s) <= decimals {
		s = strings.Repeat("0", decimals-len(s)+1) + s
	}
	whole, frac := s[:len(s)-decimals], strings.TrimRight(s[len(s)-decimals:], "0")
	if frac == "" {
		return whole
	}
	return whole + "." + frac
}
