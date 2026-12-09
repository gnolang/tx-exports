package tollbooth

import (
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

var palette = []string{"#f2b84b", "#e0724a", "#5fb59a", "#6fa8dc", "#b48ad8", "#d9d27a"}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func color(name string) string {
	h := 0
	for i := 0; i < len(name); i++ {
		h = (h*31 + int(name[i])) % 997
	}
	return palette[h%len(palette)]
}

// fmtGnot renders ugnot as GNOT with up to 6 decimals (trailing zeros trimmed).
func fmtGnot(u int64) string {
	neg := ""
	if u < 0 {
		neg, u = "-", -u
	}
	whole, frac := u/1_000_000, u%1_000_000
	if frac == 0 {
		return neg + itoa(whole)
	}
	f := strconv.Itoa(int(frac))
	f = strings.Repeat("0", 6-len(f)) + f
	f = strings.TrimRight(f, "0")
	return neg + itoa(whole) + "." + f
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:7] + ".." + s[len(s)-4:]
}

func img(alt, svg string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

const svgHead = `<svg xmlns="http://www.w3.org/2000/svg" width="720" height="260" viewBox="0 0 720 260">` +
	`<style>text{font-family:monospace;fill:#f3e6cf}.d{fill:#9a8c75;font-size:11px}.t{font-size:13px;fill:#f2b84b;letter-spacing:2px}.v{font-size:26px;font-weight:bold}</style>` +
	`<rect width="720" height="260" rx="14" fill="#14110f"/><rect x="1" y="1" width="718" height="258" rx="13" fill="none" stroke="#3a2f22"/>` +
	`<text x="24" y="30" class="t">TOLLBOOTH // PREPAID RAIL</text>`

// gauge draws the balance arc: share of (balance / (balance+spent)).
func gauge(bal, spent int64) string {
	const circ = 377 // 2*pi*60
	pct := int64(0)
	if bal+spent > 0 {
		pct = bal * 100 / (bal + spent)
	}
	return `<g transform="translate(110,150)"><circle r="60" fill="none" stroke="#2a2118" stroke-width="16"/>` +
		`<circle r="60" fill="none" stroke="#f2b84b" stroke-width="16" stroke-linecap="round" transform="rotate(-90)" stroke-dasharray="` +
		itoa(circ*pct/100) + ` ` + itoa(circ) + `"/>` +
		`<text y="6" text-anchor="middle" class="v">` + fmtGnot(bal) + `</text>` +
		`<text y="26" text-anchor="middle" class="d">GNOT balance</text></g>` +
		`<text x="110" y="238" text-anchor="middle" class="d">spent ` + fmtGnot(spent) + `</text>`
}

func bars(owner address, t int64) string {
	today := t / dayInSecond
	var arr []bucket
	if v := usage.Get(string(owner)); v != nil {
		arr = v.([]bucket)
	}
	vals := make([]int64, usageDays)
	var max int64 = 1
	for i := 0; i < usageDays; i++ {
		d := today - int64(usageDays-1-i)
		if arr != nil && arr[d%usageDays].Day == d {
			vals[i] = arr[d%usageDays].Amt
		}
		if vals[i] > max {
			max = vals[i]
		}
	}
	out := `<text x="250" y="60" class="d">usage, last 7 days (GNOT)</text>`
	for i, v := range vals {
		h := v * 120 / max
		x := 250 + i*62
		out += `<rect x="` + itoa(int64(x)) + `" y="` + itoa(210-h) + `" width="44" height="` + itoa(h) +
			`" rx="4" fill="#e0724a"/><text x="` + itoa(int64(x+22)) + `" y="226" text-anchor="middle" class="d">D-` +
			itoa(int64(usageDays-1-i)) + `</text>`
		if v > 0 {
			out += `<text x="` + itoa(int64(x+22)) + `" y="` + itoa(204-h) + `" text-anchor="middle" class="d">` + fmtGnot(v) + `</text>`
		}
	}
	return out
}

func logTable(filter func(LogEntry) bool, limit int) string {
	out := "| time | provider | amount (GNOT) | callID |\n|---|---|---|---|\n"
	n := 0
	for i := len(logs) - 1; i >= 0 && n < limit; i-- {
		e := logs[i]
		if !filter(e) {
			continue
		}
		out += "| " + itoa(e.Time) + " | [" + e.Provider + "](tollbooth:p/" + e.Provider + ") | " + fmtGnot(e.Amount) + " | `" + e.CallID + "` |\n"
		n++
	}
	if n == 0 {
		return "_no calls yet_\n"
	}
	return out
}

// Render serves "" (home), "u/<addr>" (user dashboard) and "p/<name>" (provider).
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "u/"):
		return renderUser(address(strings.TrimPrefix(path, "u/")))
	case strings.HasPrefix(path, "p/"):
		return renderProvider(strings.TrimPrefix(path, "p/"))
	}
	return "# 404\n\nTry `u/<address>` or `p/<provider>`."
}

func renderHome() string {
	dep, wd := ledger.Totals()
	svg := svgHead +
		`<text x="24" y="100" class="d">TOTAL PAID</text><text x="24" y="135" class="v">` + fmtGnot(totalPaid) + `</text>` +
		`<text x="260" y="100" class="d">PAID CALLS</text><text x="260" y="135" class="v">` + itoa(totalCall) + `</text>` +
		`<text x="440" y="100" class="d">PROVIDERS</text><text x="440" y="135" class="v">` + itoa(int64(providers.Size())) + `</text>` +
		`<text x="24" y="200" class="d">in escrow ` + fmtGnot(dep-wd) + ` GNOT · fee ` + itoa(ledger.FeeBps()) + ` bps</text></svg>`

	out := "# Tollbooth\n\n*Prepaid pay-per-call rail for AI agents.*\n\n" + img("Tollbooth overview", svg) + "\n\n## Providers\n\n"
	if providers.Size() == 0 {
		return out + "_none yet_\n"
	}
	out += "| provider | price/unit (GNOT) | calls | earned (GNOT) |\n|---|---|---|---|\n"
	providers.Iterate("", "", func(k string, v any) bool {
		p := v.(*Provider)
		a := ledger.Account(p.Addr)
		out += "| [" + p.Name + "](tollbooth:p/" + p.Name + ") | " + fmtGnot(p.Price) + " | " + itoa(a.Served) + " | " + fmtGnot(a.Earned) + " |\n"
		return false
	})
	return out + "\n## Recent calls\n\n" + logTable(func(LogEntry) bool { return true }, 10)
}

func renderUser(owner address) string {
	a := ledger.Account(owner)
	svg := svgHead + gauge(a.Balance, a.Spent) + bars(owner, now()) + `</svg>`
	return "# Dashboard " + shortAddr(owner) + "\n\n" + img("Balance and usage", svg) +
		"\n\n**" + itoa(a.Calls) + "** paid calls\n\n## Last calls\n\n" +
		logTable(func(e LogEntry) bool { return e.Owner == owner }, 20)
}

func renderProvider(name string) string {
	v := providers.Get(name)
	if v == nil {
		return "# Unknown provider `" + name + "`"
	}
	p := v.(*Provider)
	a := ledger.Account(p.Addr)
	svg := svgHead +
		`<text x="24" y="100" class="d">EARNINGS (claimable)</text><text x="24" y="135" class="v" style="fill:` + color(name) + `">` + fmtGnot(a.Balance) + `</text>` +
		`<text x="300" y="100" class="d">PRICE / UNIT</text><text x="300" y="135" class="v">` + fmtGnot(p.Price) + `</text>` +
		`<text x="500" y="100" class="d">CALLS SERVED</text><text x="500" y="135" class="v">` + itoa(a.Served) + `</text>` +
		`<text x="24" y="200" class="d">lifetime earned ` + fmtGnot(a.Earned) + ` GNOT</text></svg>`
	return ufmt.Sprintf("# Provider `%s`\n\nowner: %s\n\n", name, p.Addr.String()) + img("Provider stats", svg) +
		"\n\n## Calls\n\n" + logTable(func(e LogEntry) bool { return e.Provider == name }, 20)
}
