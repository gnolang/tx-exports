package tavern

// api.gno serves machine-readable state for the web app through Render:
//
//	"api/state"          the whole board as JSON
//	"api/player/<addr>"  one player's dividends, earnings and tends
//
// Reading through Render keeps the realm the single source of truth: the web
// app only draws what these routes return.

import (
	"strconv"
	"strings"
)

func renderState(h int64) string {
	var b strings.Builder
	b.WriteString(`{"height":`)
	b.WriteString(i64(h))
	b.WriteString(`,"owned":`)
	b.WriteString(strconv.Itoa(owned))
	b.WriteString(`,"accPerPlot":`)
	b.WriteString(i64(accPerPlot))
	b.WriteString(`,"totalTax":`)
	b.WriteString(i64(totalTax))
	b.WriteString(`,"totalFees":`)
	b.WriteString(i64(totalFees))
	b.WriteString(`,"totalVolume":`)
	b.WriteString(i64(totalVolume))
	b.WriteString(`,"totalSales":`)
	b.WriteString(strconv.Itoa(totalSales))
	b.WriteString(`,"totalTends":`)
	b.WriteString(strconv.Itoa(totalTends))
	b.WriteString(`,"txCount":`)
	b.WriteString(strconv.Itoa(txCount))
	b.WriteString(`,"rules":{"size":`)
	b.WriteString(strconv.Itoa(Size))
	b.WriteString(`,"minPrice":`)
	b.WriteString(i64(MinPrice))
	b.WriteString(`,"maxPrice":`)
	b.WriteString(i64(MaxPrice))
	b.WriteString(`,"taxBps":`)
	b.WriteString(i64(TaxBps))
	b.WriteString(`,"periodBlocks":`)
	b.WriteString(i64(PeriodBlocks))
	b.WriteString(`,"minDepositPeriods":`)
	b.WriteString(i64(MinDepositPeriods))
	b.WriteString(`,"palette":[`)
	for i, e := range Palette {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(jstr(e))
	}
	b.WriteString(`]},"plots":[`)
	first := true
	for i, p := range plots {
		if p == nil {
			continue
		}
		if !first {
			b.WriteString(",")
		}
		first = false
		owed := owedTax(p, h)
		b.WriteString(`{"x":`)
		b.WriteString(strconv.Itoa(i % Size))
		b.WriteString(`,"y":`)
		b.WriteString(strconv.Itoa(i / Size))
		b.WriteString(`,"owner":`)
		b.WriteString(jstr(p.Owner.String()))
		b.WriteString(`,"price":`)
		b.WriteString(i64(p.Price))
		b.WriteString(`,"deposit":`)
		b.WriteString(i64(p.Deposit - owed))
		b.WriteString(`,"paidFor":`)
		b.WriteString(i64(p.PaidFor))
		b.WriteString(`,"taxPaid":`)
		b.WriteString(i64(p.TaxPaid + owed))
		b.WriteString(`,"unclaimed":`)
		b.WriteString(i64(accPerPlot - p.DivSnapshot))
		b.WriteString(`,"acquired":`)
		b.WriteString(i64(p.Acquired))
		b.WriteString(`,"sales":`)
		b.WriteString(strconv.Itoa(p.Sales))
		b.WriteString(`,"tends":`)
		b.WriteString(strconv.Itoa(p.Tends))
		b.WriteString(`,"lastTend":`)
		b.WriteString(i64(p.LastTend))
		b.WriteString(`,"emoji":`)
		b.WriteString(jstr(p.Emoji))
		b.WriteString(`,"label":`)
		b.WriteString(jstr(p.Label))
		b.WriteString("}")
	}
	b.WriteString(`],"activity":[`)
	for i, line := range activity {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(jstr(line))
	}
	b.WriteString("]}")
	return b.String()
}

func renderPlayer(addr address) string {
	var b strings.Builder
	b.WriteString(`{"address":`)
	b.WriteString(jstr(addr.String()))
	b.WriteString(`,"pending":`)
	b.WriteString(i64(pendingFor(addr)))
	b.WriteString(`,"earned":`)
	b.WriteString(i64(getFrom(earned, addr)))
	b.WriteString(`,"tends":`)
	b.WriteString(strconv.Itoa(countOf(tendsBy, addr)))
	b.WriteString("}")
	return b.String()
}

func i64(n int64) string {
	return strconv.FormatInt(n, 10)
}

// jstr quotes s as a JSON string.
func jstr(s string) string {
	var b strings.Builder
	b.WriteString(`"`)
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString(`\"`)
		case r == '\\':
			b.WriteString(`\\`)
		case r < 0x20:
			b.WriteString(`\u00`)
			b.WriteString(string("0123456789abcdef"[r>>4]))
			b.WriteString(string("0123456789abcdef"[r&0xf]))
		default:
			b.WriteRune(r)
		}
	}
	b.WriteString(`"`)
	return b.String()
}
