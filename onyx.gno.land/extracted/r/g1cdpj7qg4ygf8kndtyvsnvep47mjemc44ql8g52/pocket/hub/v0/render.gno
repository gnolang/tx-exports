package hub

import (
	"strings"

	claimable "gno.land/p/g1cdpj7qg4ygf8kndtyvsnvep47mjemc44ql8g52/pocket/claimable/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	gnotDecimals = 6
	pagePath     = "/r/g1cdpj7qg4ygf8kndtyvsnvep47mjemc44ql8g52/pocket/hub/v0"
	apiPrefix    = "api/"
)

// Render serves three views:
//
//	""                         home: what this is and which sources are live
//	"<address>[?hints=a,b]"    an account page in markdown
//	"api/<address>[?hints=a,b]" the same account as JSON, for the Pocket app
func Render(path string) string {
	if strings.HasPrefix(path, apiPrefix) {
		addr, hints, ok := parseAccountPath(path[len(apiPrefix):])
		if !ok {
			return `{"error":"invalid address"}`
		}
		return renderJSON(collectAccount(addr, hints))
	}
	if path == "" || strings.HasPrefix(path, "?") {
		return renderHome()
	}
	addr, hints, ok := parseAccountPath(path)
	if !ok {
		addrPart := path
		if i := strings.Index(path, "?"); i >= 0 {
			addrPart = path[:i]
		}
		return "# Not a Gno address\n\n" + sanitize.InlineCode(addrPart) + " is not a valid g1 address.\n"
	}
	return renderAccount(collectAccount(addr, hints))
}

func parseAccountPath(p string) (address, []string, bool) {
	addrPart, query := p, ""
	if i := strings.Index(p, "?"); i >= 0 {
		addrPart, query = p[:i], p[i+1:]
	}
	addr := address(addrPart)
	if !addr.IsValid() {
		return "", nil, false
	}
	return addr, claimable.ParseHints(queryValue(query, "hints")), true
}

func renderHome() string {
	s := "# Pocket\n\n"
	s += "Everything an address holds on Gno, and everything waiting for it to collect.\n\n"
	s += "Open `" + pagePath + ":<your g1 address>` to see an account.\n\n"
	s += "## Sources\n\n"
	count := 0
	sources.Iterate("", "", func(key string, v any) bool {
		e := v.(*entry)
		status := "in review"
		if e.approved {
			status = "live"
		}
		s += ufmt.Sprintf("- %s (%s): %s\n", sanitize.InlineText(safeName(e)), sanitize.InlineCode(key), status)
		count++
		return false
	})
	if count == 0 {
		s += "No sources registered yet.\n"
	}
	return s
}

func renderAccount(a account) string {
	s := "# Pocket: " + shortAddr(a.addr) + "\n\n"
	s += "`" + a.addr.String() + "`\n\n"

	// A realm cannot see vesting, so only the total is shown here; the
	// Pocket app reads the vesting schedule over RPC.
	s += "## GNOT\n\n"
	s += "Total: **" + claimable.FormatAmount(a.ugnot, gnotDecimals) + " GNOT**\n\n"
	s += "Part of most balances is still vesting. The Pocket app shows how much is spendable right now.\n\n"

	s += "## Waiting for you\n\n"
	s += renderPending(a.sources)

	s += "## Tokens\n\n"
	s += renderTokens(a.tokens)
	return s
}

func renderPending(results []sourceResult) string {
	rows := ""
	failedNames := []string{}
	for _, r := range results {
		if r.failed {
			failedNames = append(failedNames, r.name)
			continue
		}
		name := sanitize.TableCell(r.name)
		for _, it := range r.items {
			rows += ufmt.Sprintf("| %s | %s | %s %s | [Collect](%s) |\n",
				name,
				sanitize.TableCell(it.Label),
				claimable.FormatAmount(it.Amount, it.Decimals),
				sanitize.TableCell(it.Symbol),
				it.ActionPath,
			)
		}
	}
	s := ""
	if rows == "" {
		s += "Nothing to collect right now.\n\n"
	} else {
		s += "| App | What | Amount | |\n| --- | --- | ---: | --- |\n" + rows + "\n"
	}
	if len(failedNames) > 0 {
		s += "Could not read: " + sanitize.InlineText(strings.Join(failedNames, ", ")) + ".\n\n"
	}
	return s
}

func renderTokens(tokens []tokenBalance) string {
	if len(tokens) == 0 {
		return "No registered tokens held.\n"
	}
	rows := ""
	for _, t := range tokens {
		rows += ufmt.Sprintf("| %s | %s |\n",
			sanitize.TableCell(t.symbol),
			claimable.FormatAmount(t.amount, t.decimals),
		)
	}
	return "| Token | Balance |\n| --- | ---: |\n" + rows
}

// safeName reads a source's name without letting a panicking source break
// the page.
func safeName(e *entry) (name string) {
	defer func() {
		if r := recover(); r != nil {
			name = e.pkgPath
		}
	}()
	name = e.src.Name()
	if strings.TrimSpace(name) == "" || len(name) > claimable.MaxLabelLen {
		return e.pkgPath
	}
	return name
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// queryValue returns the value of key in a "k=v&k2=v2" query string.
func queryValue(query, key string) string {
	for _, pair := range strings.Split(query, "&") {
		if strings.HasPrefix(pair, key+"=") {
			return pair[len(key)+1:]
		}
	}
	return ""
}
