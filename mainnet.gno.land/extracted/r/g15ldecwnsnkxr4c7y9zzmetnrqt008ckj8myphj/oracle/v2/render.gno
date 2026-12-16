package oracle

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g15ldecwnsnkxr4c7y9zzmetnrqt008ckj8myphj/quality/v2"
)

// Render is the oracle's public page: every asset with its verdict, the
// sources behind it, the reporters and the rules in force.
func Render(_ string) string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("# Tekel Oracle\n\n")
	b.WriteString("Crypto prices measured by [Tekel](https://github.com/Amadeus-22/tekel) reporters on public exchanges, ")
	b.WriteString("checked on-chain before use: median of independent sources, freshness and agreement.\n\n")
	writeUsage(&b)

	if feeds.Size() == 0 {
		b.WriteString("_No prices yet._\n\n")
	} else {
		b.WriteString("| Asset | Price | Confidence | Fresh sources | Spread | Status |\n")
		b.WriteString("|---|---:|---:|---:|---:|---|\n")
		feeds.Iterate("", "", func(asset string, v any) bool {
			r := v.(*feed).verdict(now)
			status := "OK"
			if !r.OK {
				status = "⚠ " + r.Reason
			}
			b.WriteString("| " + asset + " | " + FormatPrice(r.Price) + " | " + strconv.Itoa(r.Confidence) + "% | " +
				strconv.Itoa(r.Fresh) + "/" + strconv.Itoa(r.Total) + " | " + bps(r.SpreadBps) + " | " + status + " |\n")
			return false
		})
		b.WriteString("\n## Sources\n\nTrust falls when a source misses the median of the others and rises when it agrees; ")
		b.WriteString("below " + strconv.Itoa(100-quality.MaxDoubt) + "% the source is left out until it agrees again.\n\n")
		b.WriteString("| Asset | Reporter/source | Price | Age | Trust |\n|---|---|---:|---:|---:|\n")
		feeds.Iterate("", "", func(asset string, v any) bool {
			for _, q := range v.(*feed).quotes {
				b.WriteString("| " + asset + " | " + short(q.Source) + " | " + FormatPrice(q.Price) + " | " +
					strconv.FormatInt(now-q.Time, 10) + "s | " + strconv.Itoa(100-q.Doubt) + "% |\n")
			}
			return false
		})
	}

	b.WriteString("\n## Rules\n\n")
	b.WriteString("- a quote counts for " + strconv.FormatInt(rules.MaxAge, 10) + "s\n")
	b.WriteString("- at least " + strconv.Itoa(rules.MinSources) + " fresh sources\n")
	b.WriteString("- sources within " + bps(rules.MaxSpreadBps) + " of each other\n")
	b.WriteString("\n## Reporters\n\n| Reporter | Last submit | Submits |\n|---|---:|---:|\n")
	reporters.Iterate("", "", func(addr string, v any) bool {
		r := v.(*reporter)
		last := "never"
		if r.submits > 0 {
			last = strconv.FormatInt(now-r.last, 10) + "s ago"
		}
		b.WriteString("| `" + addr + "` | " + last + " | " + strconv.Itoa(r.submits) + " |\n")
		return false
	})
	b.WriteString("\n## Admin\n\n`" + Admin() + "`\n")
	return b.String()
}

// writeUsage tells a developer how to call the oracle from another realm and
// how to read confidence.
func writeUsage(b *strings.Builder) {
	b.WriteString("## Use it in your realm\n\n```go\n")
	b.WriteString("import \"" + Path + "\"\n\n")
	b.WriteString("price, at, confidence, ok := oracle.GetPrice(\"BTC/USD\")\n")
	b.WriteString("if !ok || confidence < 80 {\n\tpanic(\"price not trusted\") // stale, too few sources or sources disagree\n}\n")
	b.WriteString("// price has " + strconv.Itoa(Decimals) + " decimals; at is the unix time of the price\n```\n\n")
	b.WriteString("`oracle.Check(asset)` returns the full verdict, including why a price is not OK.\n\n")
	b.WriteString("## What confidence means\n\n")
	b.WriteString("Confidence (0-100%) is the share of sources that are fresh, times how well they agree. ")
	b.WriteString("100% means every source reported recently and agrees with the median. ")
	b.WriteString("Act only when the status is OK, and pick your own confidence floor: the example above refuses anything under 80%.\n\n")
}

// FormatPrice renders a scaled price with its decimals, trailing zeros cut.
func FormatPrice(p int64) string {
	unit := int64(1)
	for i := 0; i < Decimals; i++ {
		unit *= 10
	}
	frac := strconv.FormatInt(p%unit+unit, 10)[1:]
	frac = strings.TrimRight(frac, "0")
	if frac == "" {
		return strconv.FormatInt(p/unit, 10)
	}
	return strconv.FormatInt(p/unit, 10) + "." + frac
}

// bps renders basis points as a percentage with two decimals: 96 → "0.96%".
func bps(v int64) string {
	cents := strconv.FormatInt(v%100+100, 10)[1:]
	return strconv.FormatInt(v/100, 10) + "." + cents + "%"
}

// short keeps a reporter address readable in a table: g1abcd…wxyz/binance.
func short(source string) string {
	addr, name, _ := strings.Cut(source, "/")
	if len(addr) > 12 {
		addr = addr[:6] + "…" + addr[len(addr)-4:]
	}
	return addr + "/" + name
}
