package tavern

// api.gno serves machine-readable state for the web app through Render:
//
//	"api/state"          world 1 as JSON
//	"api/state/<n>"      world n as JSON
//	"api/worlds"         every world's seats
//	"api/player/<addr>"  one player's world, dividends, earnings and tends
//
// Reading through Render keeps the realm the single source of truth: the web
// app only draws what these routes return.

import (
	"chain/runtime"
	"strconv"
	"strings"
)

func renderAPI(path string) string {
	h := runtime.ChainHeight()
	switch {
	case path == "state":
		view(0)
		return renderState(h)
	case strings.HasPrefix(path, "state/"):
		n, err := strconv.Atoi(strings.TrimPrefix(path, "state/"))
		if err != nil || !view(n-1) {
			return `{"error":"no such world"}`
		}
		return renderState(h)
	case path == "worlds":
		return renderWorlds()
	case strings.HasPrefix(path, "player/"):
		return renderPlayer(address(strings.TrimPrefix(path, "player/")))
	}
	return `{"error":"unknown route"}`
}

func renderWorlds() string {
	var b strings.Builder
	b.WriteString(`{"maxHolders":`)
	b.WriteString(strconv.Itoa(MaxHolders))
	b.WriteString(`,"open":`)
	b.WriteString(strconv.Itoa(openWorld() + 1))
	b.WriteString(`,"worlds":[`)
	for i, x := range worlds {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"world":`)
		b.WriteString(strconv.Itoa(i + 1))
		b.WriteString(`,"holders":`)
		b.WriteString(strconv.Itoa(x.holders))
		b.WriteString(`,"owned":`)
		b.WriteString(strconv.Itoa(x.owned))
		b.WriteString("}")
	}
	b.WriteString("]}")
	return b.String()
}

func renderState(h int64) string {
	var b strings.Builder
	b.WriteString(`{"height":`)
	b.WriteString(i64(h))
	b.WriteString(`,"world":`)
	b.WriteString(strconv.Itoa(worldNum()))
	b.WriteString(`,"worlds":`)
	b.WriteString(strconv.Itoa(len(worlds)))
	b.WriteString(`,"holders":`)
	b.WriteString(strconv.Itoa(wd.holders))
	b.WriteString(`,"maxHolders":`)
	b.WriteString(strconv.Itoa(MaxHolders))
	b.WriteString(`,"owned":`)
	b.WriteString(strconv.Itoa(wd.owned))
	b.WriteString(`,"accPerPlot":`)
	b.WriteString(i64(wd.accPerPlot))
	b.WriteString(`,"accPerCare":`)
	b.WriteString(i64(wd.accPerCare))
	b.WriteString(`,"shares":`)
	b.WriteString(i64(wd.shares))
	b.WriteString(`,"totalTax":`)
	b.WriteString(i64(wd.totalTax))
	b.WriteString(`,"totalFees":`)
	b.WriteString(i64(wd.totalFees))
	b.WriteString(`,"totalVolume":`)
	b.WriteString(i64(wd.totalVolume))
	b.WriteString(`,"totalSales":`)
	b.WriteString(strconv.Itoa(wd.totalSales))
	b.WriteString(`,"totalTends":`)
	b.WriteString(strconv.Itoa(wd.totalTends))
	b.WriteString(`,"txCount":`)
	b.WriteString(strconv.Itoa(wd.txCount))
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
	b.WriteString(`,"baseShares":`)
	b.WriteString(i64(BaseShares))
	b.WriteString(`,"maxShares":`)
	b.WriteString(i64(MaxShares))
	b.WriteString(`,"fullCareTends":`)
	b.WriteString(i64(FullCareTends))
	b.WriteString(`,"careGapBlocks":`)
	b.WriteString(i64(CareGapBlocks))
	b.WriteString(`,"palette":[`)
	for i, e := range Palette {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(jstr(e))
	}
	b.WriteString(`]},"plots":[`)
	first := true
	for i, p := range wd.plots {
		if p == nil {
			continue
		}
		if !first {
			b.WriteString(",")
		}
		first = false
		owed, _ := owedTax(p, h)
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
		b.WriteString(i64(unclaimedOf(p)))
		b.WriteString(`,"shares":`)
		b.WriteString(i64(p.Shares))
		b.WriteString(`,"acquired":`)
		b.WriteString(i64(p.Acquired))
		b.WriteString(`,"sales":`)
		b.WriteString(strconv.Itoa(p.Sales))
		b.WriteString(`,"tends":`)
		b.WriteString(strconv.Itoa(p.Tends))
		b.WriteString(`,"lastTend":`)
		b.WriteString(i64(p.LastTend))
		b.WriteString(`,"recentTends":`)
		b.WriteString(i64(recentTends(p, h)))
		b.WriteString(`,"tendDay":`)
		b.WriteString(i64(p.TendDay))
		b.WriteString(`,"tendCur":`)
		b.WriteString(i64(p.TendCur))
		b.WriteString(`,"tendPrev":`)
		b.WriteString(i64(p.TendPrev))
		b.WriteString(`,"lastCare":`)
		b.WriteString(i64(p.LastCare))
		b.WriteString(`,"emoji":`)
		b.WriteString(jstr(p.Emoji))
		b.WriteString(`,"label":`)
		b.WriteString(jstr(p.Label))
		b.WriteString("}")
	}
	b.WriteString(`],"activity":[`)
	for i, line := range wd.activity {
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
	b.WriteString(`,"seat":`)
	b.WriteString(strconv.Itoa(seatOf(addr) + 1))
	b.WriteString(`,"home":`)
	b.WriteString(strconv.Itoa(homeWorld(addr) + 1))
	b.WriteString(`,"pending":`)
	b.WriteString(i64(pendingFor(addr)))
	b.WriteString(`,"earned":`)
	var earnedAll int64
	for _, x := range worlds {
		earnedAll += getFrom(x.earned, addr)
	}
	b.WriteString(i64(earnedAll))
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
