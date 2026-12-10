package launchpad

import (
	"strconv"
	"strings"

	"gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/curve/v0"
	"gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/score/v0"
)

// Render serves gnoweb pages:
//
//	""             token list
//	"token/<SYM>"  token page: score, label, curve progress, fees, tax history
//	"stats"        realm statistics
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "token/"):
		return renderToken(strings.TrimPrefix(path, "token/"))
	case path == "stats":
		return renderStats()
	default:
		return "# Not found\n\n[← Tapster](" + link("") + ")\n"
	}
}

func link(p string) string {
	// realmPath is "gno.land/r/..."; gnoweb links are "/r/...:path".
	base := strings.TrimPrefix(realmPath, "gno.land")
	if p == "" {
		return base
	}
	return base + ":" + p
}

// fmtUnits formats base units with 6 decimals, trimmed (e.g. 1.5).
func fmtUnits(v int64) string {
	neg := v < 0
	if neg {
		v = -v
	}
	whole := v / 1_000_000
	frac := v % 1_000_000
	s := groupThousands(whole)
	if frac != 0 {
		f := strconv.FormatInt(frac+1_000_000, 10)[1:]
		f = strings.TrimRight(f, "0")
		if len(f) > 2 {
			f = f[:2]
		}
		if f != "" && f != "00" {
			s += "." + f
		}
	}
	if neg {
		return "-" + s
	}
	return s
}

func groupThousands(v int64) string {
	s := strconv.FormatInt(v, 10)
	n := len(s)
	if n <= 3 {
		return s
	}
	var b strings.Builder
	pre := n % 3
	if pre > 0 {
		b.WriteString(s[:pre])
	}
	for i := pre; i < n; i += 3 {
		if b.Len() > 0 {
			b.WriteString(",")
		}
		b.WriteString(s[i : i+3])
	}
	return b.String()
}

func pct(bps int64) string {
	return strconv.FormatInt(bps/100, 10) + "." + strconv.FormatInt(bps%100/10, 10) + "%"
}

func labelBadge(r score.Result) string {
	switch r.Label {
	case score.LabelVerified:
		return "✅ **✓ Tapster Verified** — " + strconv.Itoa(r.Score) + "/100"
	case score.LabelBasic:
		return "🟡 **Đạt cơ bản / Basic** — " + strconv.Itoa(r.Score) + "/100"
	case score.LabelHoneypot:
		return "⛔ **HONEYPOT** — 0/100"
	default:
		return "⚪ " + strconv.Itoa(r.Score) + "/100"
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🍺 Tapster\n\n")
	b.WriteString("Tạo token sạch trên Gno.land và chấm điểm mọi token. / Create clean tokens on Gno.land and score any token.\n\n")
	b.WriteString("Every token here is a plain GRC20: no blacklist, no pause, no clawback, no transfer tax. ")
	b.WriteString("Fees (1% platform + 0–5% creator, ≤6%) and the 99% anti-snipe tax exist only inside bonding Buy/Sell.\n\n")
	if len(order) == 0 {
		b.WriteString("_No token launched yet._\n")
		return b.String()
	}
	b.WriteString("| Token | Curve | Progress | Score | Status |\n|---|---|---|---|---|\n")
	for _, sym := range Symbols() {
		t := mustGet(sym)
		r := Score(sym)
		ver := t.Params.Version
		if t.Params.IsDemo {
			ver += " ⚠️ demo"
		}
		b.WriteString("| [" + t.Name + " ($" + sym + ")](" + link("token/"+sym) + ") | " + ver + " | " +
			pct(t.Sold*10_000/t.Params.SoldOnCurve) + " | " + r.Summary() + " | " + t.Status + " |\n")
	}
	b.WriteString("\n[Stats](" + link("stats") + ")\n")
	return b.String()
}

func renderToken(sym string) string {
	if !launches.Has(sym) {
		return "# Not found\n\nNo token `" + sym + "`.\n\n[← Tapster](" + link("") + ")\n"
	}
	t := mustGet(sym)
	in := GetInfo(sym)
	r := Score(sym)
	var b strings.Builder
	b.WriteString("# " + t.Name + " ($" + sym + ")\n\n")
	if t.Params.IsDemo {
		b.WriteString("> ⚠️ **" + curve.DemoBadge + "**  \n")
		b.WriteString("> Đường cong `demo-v1` đầy khi quỹ bonding có 200 GNOT testnet. Phí tạo pool GnoSwap 100 GNS được trả trước bằng hũ phí 1%, phần thiếu lấy từ quỹ bonding (D27).\n\n")
	}
	b.WriteString(labelBadge(r) + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Creator | " + t.Creator.String() + " |\n")
	b.WriteString("| Curve | " + t.Params.Version + " |\n")
	b.WriteString("| Status | " + in.Status + " |\n")
	b.WriteString("| Progress | " + pct(in.ProgressBps) + " (" + fmtUnits(in.Sold) + " / " + fmtUnits(in.SoldOnCurve) + " tokens) |\n")
	b.WriteString("| Bonding fund (R) | " + fmtUnits(in.Reserve) + " WUGNOT |\n")
	b.WriteString("| Fee pot (1%) | " + fmtUnits(in.FeePot) + " WUGNOT |\n")
	b.WriteString("| FDV | " + fmtUnits(in.FDV) + " GNOT |\n")
	b.WriteString("| Fees | platform 1% + creator " + pct(int64(in.CreatorTaxBps)) + " |\n")
	tl := "no"
	if in.TaxLocked {
		tl = "yes 🔒"
	}
	b.WriteString("| Tax locked | " + tl + " |\n")
	as := "off"
	if in.AntiSnipeActive {
		as = "ON (99% for non-creator buys)"
	}
	b.WriteString("| Anti-snipe (2 blocks) | " + as + " |\n")
	b.WriteString("| Trades / holders | " + strconv.FormatInt(in.Trades, 10) + " / " + strconv.Itoa(in.Holders) + " |\n")
	b.WriteString("| GRC20 key | `" + in.TokenKey + "` |\n")
	if t.Links.X != "" || t.Links.Telegram != "" || t.Links.Website != "" {
		b.WriteString("| Links | ")
		if t.Links.X != "" {
			b.WriteString("[X](" + t.Links.X + ") ")
		}
		if t.Links.Telegram != "" {
			b.WriteString("[Telegram](" + t.Links.Telegram + ") ")
		}
		if t.Links.Website != "" {
			b.WriteString("[Website](" + t.Links.Website + ")")
		}
		b.WriteString(" |\n")
	}

	b.WriteString("\n## Score (" + r.RuleVersion + ")\n\n| Rule | Points |\n|---|---|\n")
	for _, f := range r.Findings {
		b.WriteString("| " + f.Message + " | " + strconv.Itoa(f.Points) + "/" + strconv.Itoa(f.Max) + " |\n")
	}

	if t.Graduation.Done {
		gr := t.Graduation
		b.WriteString("\n## Graduated to GnoSwap ✅\n\n| | |\n|---|---|\n")
		b.WriteString("| Pool | `" + gr.PoolPath + "` |\n")
		b.WriteString("| LP position (locked, owned by this realm) | #" + strconv.FormatUint(gr.PositionID, 10) + " |\n")
		b.WriteString("| Cost (100 GNS + LP) | " + fmtUnits(gr.CostTotal) + " WUGNOT |\n")
		b.WriteString("| From fee pot / from bonding fund | " + fmtUnits(gr.FromFeePot) + " / " + fmtUnits(gr.FromBondingFund) + " WUGNOT |\n")
		b.WriteString("| WUGNOT into LP | " + fmtUnits(gr.LPWugnot) + " |\n")
		b.WriteString("| LP tokens paired / burned | " + fmtUnits(gr.LPTokensPaired) + " / " + fmtUnits(gr.LPTokensBurned) + " |\n")
	}
	g := PreviewGraduationFunding(sym)
	b.WriteString("\n## Graduation preview (D27)\n\n")
	b.WriteString("| | WUGNOT |\n|---|---|\n")
	b.WriteString("| Cost (100 GNS + 5%, est.) | " + fmtUnits(g.CostTotal) + " |\n")
	b.WriteString("| From fee pot | " + fmtUnits(g.FromFeePot) + " |\n")
	b.WriteString("| From bonding fund | " + fmtUnits(g.FromBondingFund) + " |\n")
	b.WriteString("| Into LP | " + fmtUnits(g.LPWugnot) + " |\n")
	b.WriteString("| LP tokens paired / burned | " + fmtUnits(g.LPTokensPaired) + " / " + fmtUnits(g.LPTokensBurned) + " |\n")

	b.WriteString("\n## Tax history\n\n| Time (unix) | Change | From | To | Effective |\n|---|---|---|---|---|\n")
	for _, c := range TaxHistory(sym) {
		b.WriteString("| " + strconv.FormatInt(c.At, 10) + " | " + c.Kind + " | " + pct(int64(c.FromBps)) + " | " +
			pct(int64(c.ToBps)) + " | " + strconv.FormatInt(c.Effective, 10) + " |\n")
	}

	if in.Status == StatusFull {
		b.WriteString("\n## Graduate (anyone)\n\n<gno-form exec=\"Graduate\">\n")
		b.WriteString("  <gno-input name=\"symbol\" type=\"text\" value=\"" + sym + "\" />\n")
		b.WriteString("  <gno-input name=\"gnsSwapMaxIn\" type=\"number\" placeholder=\"0 = live quote + 5%\" />\n</gno-form>\n")
	}
	if in.Status == StatusBonding {
		b.WriteString("\n## Trade (Pro)\n\n")
		b.WriteString("Approve this realm on `gno.land/r/gnoland/wugnot` first. Amounts are base units (1 GNOT = 1000000).\n\n")
		b.WriteString("<gno-form exec=\"Buy\">\n")
		b.WriteString("  <gno-input name=\"symbol\" type=\"text\" value=\"" + sym + "\" />\n")
		b.WriteString("  <gno-input name=\"wugnotIn\" type=\"number\" placeholder=\"WUGNOT in (ugnot)\" />\n")
		b.WriteString("  <gno-input name=\"minTokensOut\" type=\"number\" placeholder=\"min tokens out (base units)\" />\n")
		b.WriteString("</gno-form>\n\n")
		b.WriteString("<gno-form exec=\"Sell\">\n")
		b.WriteString("  <gno-input name=\"symbol\" type=\"text\" value=\"" + sym + "\" />\n")
		b.WriteString("  <gno-input name=\"tokenAmount\" type=\"number\" placeholder=\"tokens (base units)\" />\n")
		b.WriteString("  <gno-input name=\"minWugnotOut\" type=\"number\" placeholder=\"min WUGNOT out (ugnot)\" />\n")
		b.WriteString("</gno-form>\n")
	}
	b.WriteString("\n[← Tapster](" + link("") + ")\n")
	return b.String()
}

func renderStats() string {
	var trades int64
	var demo int
	for _, sym := range order {
		t := mustGet(sym)
		trades += t.Trades
		if t.Params.IsDemo {
			demo++
		}
	}
	return "# Tapster stats\n\n" +
		"| | |\n|---|---|\n" +
		"| Tokens launched | " + strconv.Itoa(len(order)) + " (" + strconv.Itoa(demo) + " demo-v1) |\n" +
		"| Bonding trades | " + strconv.FormatInt(trades, 10) + " |\n\n" +
		"Counts are read from on-chain state; every trade is a transaction that directly calls this realm.\n\n" +
		"[← Tapster](" + link("") + ")\n"
}
