package strikeladder

import (
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

func fmtUnits(u int64) string {
	neg := ""
	if u < 0 {
		neg = "-"
		u = -u
	}
	return neg + ufmt.Sprintf("%d", u/Unit) + "." + padN(u%Unit, 4)
}

func fmtCredits2(u int64) string {
	neg := ""
	if u < 0 {
		neg = "-"
		u = -u
	}
	return neg + ufmt.Sprintf("%d", u/Unit) + "." + padN((u%Unit)/100, 2)
}

func fmtUSD(cents int64) string {
	return "$" + ufmt.Sprintf("%d", cents/100) + "." + padN(cents%100, 2)
}

func fmtTime(t int64) string {
	return time.Unix(t, 0).UTC().Format("2006-01-02 15:04") + " UTC"
}

func pct(bps int64) string {
	return ufmt.Sprintf("%d", bps/100) + "." + padN(bps%100, 2) + "%"
}

func bar(bps int64) string {
	n := int(bps / 500) // 20 cells
	if n < 0 {
		n = 0
	}
	if n > 20 {
		n = 20
	}
	return strings.Repeat("█", n) + strings.Repeat("░", 20-n)
}

func link(label, fn, args string) string {
	return ufmt.Sprintf("[%s](%s$help&func=%s&%s)", label, strings.TrimPrefix(rpath, "gno.land"), fn, args)
}

func statusText(m *Market) string {
	switch m.Status {
	case StatusResolved:
		if m.YesWon {
			return "resolved: **YES** (final " + fmtUSD(m.FinalCents) + ")"
		}
		return "resolved: **NO** (final " + fmtUSD(m.FinalCents) + ")"
	case StatusVoid:
		return "void"
	}
	if now() >= m.ExpiryUnix {
		return "expired, awaiting keeper"
	}
	return "open"
}

// Render serves gnoweb. Paths: "" (ladders), "m/<id>", "me/<address>", "top".
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "top":
		return renderTop()
	case len(parts) == 2 && parts[0] == "m":
		id := 0
		for _, c := range parts[1] {
			if c < '0' || c > '9' {
				return "# 404\n\nbad market id\n"
			}
			id = id*10 + int(c-'0')
		}
		if markets.Get(pad(id)) == nil {
			return "# 404\n\nno such market\n"
		}
		return renderMarket(id)
	case len(parts) == 2 && parts[0] == "me":
		return renderMe(address(parts[1]))
	}
	return "# 404\n"
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# StrikeLadder\n\n")
	sb.WriteString("**Will the asset be at or above the strike at expiry?** Every rung is a two-sided pool, seeded at the digital-option fair value computed on chain from spot, strike, volatility and time left. Play money, testnet, no sign-up: take 1,000 credits from the faucet and trade.\n\n")
	sb.WriteString(ufmt.Sprintf("%s · [leaderboard](%s:top) · markets: %d · traders: %d\n\n", link("Faucet (1,000 credits / hour)", "Faucet", ""), strings.TrimPrefix(rpath, "gno.land"), MarketCount(), traders.Size()))

	// Group open markets by asset+expiry, strikes ascending (ids are created ascending per ladder).
	type grp struct {
		key string
		ids []int
	}
	var groups []*grp
	idx := map[string]*grp{}
	settled := 0
	markets.Iterate("", "", func(_ string, v any) bool {
		m := v.(*Market)
		if m.Status != StatusOpen {
			settled++
			return false
		}
		k := m.Asset + " · expires " + fmtTime(m.ExpiryUnix)
		g := idx[k]
		if g == nil {
			g = &grp{key: k}
			idx[k] = g
			groups = append(groups, g)
		}
		g.ids = append(g.ids, m.ID)
		return false
	})
	if len(groups) == 0 {
		sb.WriteString("_No open ladders right now. The keeper rolls a new one every few hours._\n\n")
	}
	for _, g := range groups {
		sb.WriteString("## " + g.key + "\n\n")
		sb.WriteString("| Strike | P(YES) | | Volume | |\n|---|---|---|---|---|\n")
		for _, id := range g.ids {
			m := getMarket(id)
			py := PriceYesBps(m.Yes, m.No)
			sb.WriteString(ufmt.Sprintf("| %s | %s | `%s` | %s | [open](%s:m/%d) |\n",
				fmtUSD(m.StrikeCents), pct(py), bar(py), fmtCredits2(m.Volume), strings.TrimPrefix(rpath, "gno.land"), m.ID))
		}
		sb.WriteString("\n")
	}
	sb.WriteString(ufmt.Sprintf("_%d settled markets are listed on their own pages (m/<id>)._\n", settled))
	return sb.String()
}

func renderMarket(id int) string {
	m := getMarket(id)
	py := PriceYesBps(m.Yes, m.No)
	base := strings.TrimPrefix(rpath, "gno.land")
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# #%d: %s ≥ %s at %s\n\n", m.ID, m.Asset, fmtUSD(m.StrikeCents), fmtTime(m.ExpiryUnix)))
	sb.WriteString("Status: " + statusText(m) + "\n\n")
	sb.WriteString(ufmt.Sprintf("`%s`  **YES %s** / NO %s\n\n", bar(py), pct(py), pct(10000-py)))
	sb.WriteString(ufmt.Sprintf("Seeded at fair value %s · pool %s YES / %s NO · volume %s credits over %d trades\n\n",
		pct(m.SeedPBps), fmtCredits2(m.Yes), fmtCredits2(m.No), fmtCredits2(m.Volume), m.Trades))
	if m.Status == StatusOpen && now() < m.ExpiryUnix {
		sb.WriteString("### Trade\n\n")
		for _, c := range []string{"10", "50", "100"} {
			sb.WriteString(link("Buy YES "+c, "BuyYes", "id="+ufmt.Sprintf("%d", m.ID)+"&credits="+c+"&minShares=0") + " · ")
			sb.WriteString(link("Buy NO "+c, "BuyNo", "id="+ufmt.Sprintf("%d", m.ID)+"&credits="+c+"&minShares=0") + "\n\n")
		}
		sb.WriteString(link("Sell YES", "SellYes", ufmt.Sprintf("id=%d", m.ID)) + " · " + link("Sell NO", "SellNo", ufmt.Sprintf("id=%d", m.ID)) + "\n\n")
	} else if m.Status != StatusOpen {
		sb.WriteString(link("Redeem my shares", "Redeem", ufmt.Sprintf("id=%d", m.ID)) + "\n\n")
	}
	sb.WriteString(ufmt.Sprintf("[← all ladders](%s)\n", base))
	return sb.String()
}

func renderMe(a address) string {
	base := strings.TrimPrefix(rpath, "gno.land")
	var sb strings.Builder
	sb.WriteString("# " + string(a) + "\n\n")
	sb.WriteString(ufmt.Sprintf("Credits: **%s** · net worth (marked to market): **%s**\n\n", fmtCredits2(balanceOf(a)), fmtCredits2(NetWorth(a))))
	v := byUser.Get(string(a))
	if v == nil {
		sb.WriteString("_No positions yet._\n")
	} else {
		sb.WriteString("| Market | YES | NO | |\n|---|---|---|---|\n")
		for _, id := range v.([]int) {
			p := getPos(id, a)
			if p.Yes == 0 && p.No == 0 {
				continue
			}
			m := getMarket(id)
			sb.WriteString(ufmt.Sprintf("| [#%d %s ≥ %s](%s:m/%d) | %s | %s | %s |\n", id, m.Asset, fmtUSD(m.StrikeCents), base, id, fmtCredits2(p.Yes), fmtCredits2(p.No), statusText(m)))
		}
	}
	sb.WriteString(ufmt.Sprintf("\n[← all ladders](%s)\n", base))
	return sb.String()
}

func renderTop() string {
	base := strings.TrimPrefix(rpath, "gno.land")
	type row struct {
		a  string
		nw int64
	}
	var rows []row
	traders.Iterate("", "", func(k string, _ any) bool {
		if !keepers.Has(k) {
			rows = append(rows, row{k, NetWorth(address(k))})
		}
		return false
	})
	// insertion sort, descending; fine for the small trader set shown here
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rows[j].nw > rows[j-1].nw; j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	var sb strings.Builder
	sb.WriteString("# Leaderboard\n\nNet worth = credits + open positions marked to the pool price + settled-unredeemed shares. Keepers (the house) are excluded. Everyone starts from the faucet's 1,000.\n\n")
	sb.WriteString("| # | Trader | Net worth |\n|---|---|---|\n")
	for i, r := range rows {
		if i >= 20 {
			break
		}
		sb.WriteString(ufmt.Sprintf("| %d | [%s](%s:me/%s) | %s |\n", i+1, r.a, base, r.a, fmtCredits2(r.nw)))
	}
	sb.WriteString(ufmt.Sprintf("\n[← all ladders](%s)\n", base))
	return sb.String()
}
